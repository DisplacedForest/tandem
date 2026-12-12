import Foundation
import GRDB

enum MessageState: String, Sendable, Hashable {
    case streaming
    case complete
    case interrupted
}

protocol ChatRepository: Sendable {
    func listConversations() throws -> [Conversation]
    func messages(conversationID: String) throws -> [Message]
    func recentMessages(conversationID: String, limit: Int) throws -> [Message]
    func saveConversation(_ conversation: Conversation) throws
    func saveMessage(_ message: Message, conversationID: String, ordinal: Int) throws
    func deleteConversation(_ id: String) throws
    func conversation(originType: String, originID: String) throws -> Conversation?
    func createOriginConversation(_ conversation: Conversation, seed: Message) throws
    func referencedAttachmentFileNames() throws -> Set<String>
}

protocol NativeMemoryRepository: Sendable {
    func allMemories() throws -> [NativeMemoryRecord]
    func approvedMemories() throws -> [NativeMemoryRecord]
    func extractionMemories() throws -> [NativeMemoryRecord]
    func pendingProposals() throws -> [NativeMemoryProposal]
    func saveMemory(_ memory: NativeMemoryRecord, decision: NativeMemoryDecision, note: String, expected: NativeMemoryRecord?) throws
    func saveProposal(_ proposal: NativeMemoryProposal) throws
    func decideProposal(
        _ id: String, status: NativeMemoryProposalStatus, note: String, memoryID: String?
    ) throws
    func deleteMemory(_ id: String, note: String) throws
    func memoryChanges(limit: Int) throws -> [NativeMemoryChange]
}

extension NativeMemoryRepository {
    func saveMemory(_ memory: NativeMemoryRecord, decision: NativeMemoryDecision, note: String) throws {
        try saveMemory(memory, decision: decision, note: note, expected: nil)
    }

    func decideProposal(_ id: String, status: NativeMemoryProposalStatus) throws {
        try decideProposal(
            id, status: status,
            note: status == .accepted ? "Approved memory proposal" : "Dismissed memory proposal",
            memoryID: nil)
    }

    func deleteMemory(_ id: String) throws {
        try deleteMemory(id, note: "Deleted by the user")
    }
}

final class LocalChatRepository: ChatRepository, NativeMemoryRepository, NativePromptLibraryRepository,
    @unchecked Sendable {
    let database: DatabaseQueue
    let artifactDirectory: URL
    let projectsDirectory: URL
    let createdThisLaunch: Bool

    static var defaultURL: URL { AppLocations.current.database }

    convenience init() throws {
        try self.init(url: Self.defaultURL)
    }

    init(url: URL, artifactDirectory: URL = NativeAttachmentStore.standardDirectory,
         projectsDirectory: URL = LocalChatRepository.standardProjectsDirectory) throws {
        AppLocations.refuseRealFile(url)
        for location in [url, artifactDirectory, projectsDirectory] { AppLocations.refuseRealData(location) }
        self.artifactDirectory = artifactDirectory
        self.projectsDirectory = projectsDirectory
        createdThisLaunch = !FileManager.default.fileExists(atPath: url.path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var configuration = Configuration()
        configuration.busyMode = .timeout(0.25)
        configuration.prepareDatabase { db in try db.execute(sql: "PRAGMA foreign_keys = ON") }
        database = try DatabaseQueue(path: url.path, configuration: configuration)
        try migrate()
        try recoverInterruptedMessages()
    }

    init(inMemory: Bool, artifactDirectory: URL = NativeAttachmentStore.standardDirectory,
         projectsDirectory: URL = LocalChatRepository.standardProjectsDirectory) throws {
        for location in [artifactDirectory, projectsDirectory] { AppLocations.refuseRealData(location) }
        self.artifactDirectory = artifactDirectory
        self.projectsDirectory = projectsDirectory
        createdThisLaunch = true
        database = try DatabaseQueue()
        try migrate()
        try recoverInterruptedMessages()
    }

    static func migrator() -> DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("nativeChatV1") { db in
            try db.execute(sql: """
                CREATE TABLE conversations (
                    id TEXT PRIMARY KEY NOT NULL,
                    title TEXT NOT NULL,
                    created_at DOUBLE NOT NULL,
                    updated_at DOUBLE NOT NULL,
                    pinned INTEGER NOT NULL DEFAULT 0
                );
                CREATE TABLE messages (
                    id TEXT PRIMARY KEY NOT NULL,
                    conversation_id TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
                    ordinal INTEGER NOT NULL,
                    role TEXT NOT NULL CHECK (role IN ('user', 'assistant')),
                    content TEXT NOT NULL,
                    created_at DOUBLE NOT NULL,
                    state TEXT NOT NULL CHECK (state IN ('streaming', 'complete', 'interrupted')),
                    failure TEXT,
                    model_id TEXT,
                    UNIQUE(conversation_id, ordinal)
                );
                CREATE INDEX messages_conversation_order ON messages(conversation_id, ordinal);
                """)
        }
        migrator.registerMigration("nativeChatToolActivityV2") { db in
            try db.alter(table: "messages") { table in
                table.add(column: "tool_activity_json", .text)
            }
        }
        migrator.registerMigration("nativeMemoryV3") { db in
            try db.execute(sql: """
                CREATE TABLE native_memories (
                    id TEXT PRIMARY KEY NOT NULL,
                    title TEXT NOT NULL,
                    summary TEXT NOT NULL,
                    details_json TEXT NOT NULL,
                    library_group TEXT NOT NULL,
                    category TEXT NOT NULL,
                    bank TEXT NOT NULL,
                    durability TEXT NOT NULL,
                    expiry DOUBLE,
                    status TEXT NOT NULL,
                    embedding_json TEXT,
                    embedding_state TEXT NOT NULL,
                    source_conversation_id TEXT,
                    source_message_id TEXT,
                    created_at DOUBLE NOT NULL,
                    updated_at DOUBLE NOT NULL,
                    record_json TEXT NOT NULL
                );
                CREATE INDEX native_memories_recall ON native_memories(status, bank, expiry);
                CREATE TABLE native_memory_proposals (
                    id TEXT PRIMARY KEY NOT NULL,
                    kind TEXT NOT NULL,
                    status TEXT NOT NULL,
                    target_ids_json TEXT NOT NULL,
                    source_conversation_id TEXT,
                    source_message_id TEXT,
                    created_at DOUBLE NOT NULL,
                    proposal_json TEXT NOT NULL
                );
                CREATE INDEX native_memory_proposals_status ON native_memory_proposals(status, created_at);
                CREATE TABLE native_memory_changes (
                    id TEXT PRIMARY KEY NOT NULL,
                    memory_id TEXT,
                    proposal_id TEXT,
                    decision TEXT NOT NULL,
                    note TEXT NOT NULL,
                    created_at DOUBLE NOT NULL,
                    change_json TEXT NOT NULL
                );
                """)
        }
        migrator.registerMigration("nativeMemoryConversationExclusionV4") { db in
            try db.alter(table: "conversations") { table in
                table.add(column: "memory_excluded", .boolean).notNull().defaults(to: false)
            }
        }
        migrator.registerMigration("pulseContinuationV5") { db in
            try db.alter(table: "conversations") { table in
                table.add(column: "origin_type", .text)
                table.add(column: "origin_id", .text)
            }
            try db.execute(sql: """
                CREATE UNIQUE INDEX conversations_origin
                ON conversations(origin_type, origin_id)
                WHERE origin_type IS NOT NULL AND origin_id IS NOT NULL
                """)
            try db.alter(table: "messages") { table in
                table.add(column: "content_type", .text).notNull().defaults(to: "text")
                table.add(column: "metadata_json", .text)
            }
        }
        migrator.registerMigration("nativeAttachmentsV6") { db in
            try db.alter(table: "messages") { table in
                table.add(column: "attachments_json", .text)
            }
        }
        migrator.registerMigration("attachmentRoutingV7") { db in
            try db.alter(table: "messages") { table in
                table.add(column: "route_json", .text)
            }
        }
        migrator.registerMigration("messageSourcesV8") { db in
            try db.alter(table: "messages") { table in
                table.add(column: "sources_json", .text)
            }
        }
        migrator.registerMigration("promptLibraryV9") { db in
            try db.execute(sql: """
                CREATE TABLE prompt_profiles (
                    id TEXT PRIMARY KEY NOT NULL,
                    name TEXT NOT NULL,
                    scope TEXT NOT NULL CHECK (scope IN ('persona', 'user')),
                    content TEXT NOT NULL,
                    created_at DOUBLE NOT NULL,
                    updated_at DOUBLE NOT NULL
                );
                CREATE TABLE reusable_prompts (
                    id TEXT PRIMARY KEY NOT NULL,
                    name TEXT NOT NULL,
                    content TEXT NOT NULL,
                    created_at DOUBLE NOT NULL,
                    updated_at DOUBLE NOT NULL
                );
                CREATE TABLE prompt_revisions (
                    id TEXT PRIMARY KEY NOT NULL,
                    entity_id TEXT NOT NULL,
                    content TEXT NOT NULL,
                    created_at DOUBLE NOT NULL
                );
                CREATE INDEX prompt_revisions_entity ON prompt_revisions(entity_id, created_at);
                """)
            try db.alter(table: "conversations") { table in
                table.add(column: "instructions", .text)
            }
        }
        migrator.registerMigration("knowledgeGroundingV10") { db in
            try db.alter(table: "conversations") { table in
                table.add(column: "grounding_json", .text)
            }
        }
        migrator.registerMigration("nativeTaskHandoffV11") { db in
            try Self.migrateNativeTasks(db)
        }
        migrator.registerMigration("nativeTaskDisplayV12") { db in
            try Self.migrateNativeTaskDisplay(db)
        }
        migrator.registerMigration("nativeConversationTurnsV13") { db in
            try Self.migrateConversationTurns(db)
        }
        migrator.registerMigration("nativeMemoryEvidenceV14") { db in
            try Self.migrateMemoryEvidence(db)
        }
        migrator.registerMigration("runtimeMemorySourcesV15") { db in
            try Self.migrateRuntimeMemorySources(db)
        }
        migrator.registerMigration("nativeDomainStateV16") { db in
            try Self.migrateDomainState(db)
        }
        migrator.registerMigration("nativeDomainRemovedProposalsV17") { db in
            try db.execute(sql: "CREATE TABLE native_domain_removed_proposals (id TEXT PRIMARY KEY NOT NULL)")
        }
        migrator.registerMigration("conversationTitleSourceV18") { db in
            try db.execute(sql: "ALTER TABLE conversations ADD COLUMN title_source TEXT NOT NULL DEFAULT 'fallback'")
            try db.execute(sql: "UPDATE conversations SET title_source = 'kept'")
        }
        migrator.registerMigration("nativeTaskEngineV19") { db in try NativeTaskStore.migrate(db) }
        migrator.registerMigration("nativeSchedulesV20") { db in try NativeScheduleStore.migrate(db) }
        migrator.registerMigration("conversationFolderGrantsV21") { db in
            try db.execute(sql: "ALTER TABLE conversations ADD COLUMN grants_json TEXT")
        }
        migrator.registerMigration("nativeMemoryVectorsV22") { db in try Self.migrateMemoryVectors(db) }
        migrator.registerMigration("conversationRulesV23") { db in
            try db.execute(sql: "ALTER TABLE conversations ADD COLUMN rules_json TEXT")
        }
        migrator.registerMigration("artifactsV24") { db in try Self.migrateArtifacts(db) }
        migrator.registerMigration("projectsV25") { db in try Self.migrateProjects(db) }
        migrator.registerMigration("nativeScheduleCheckInsV27") { db in try NativeScheduleStore.migrateCheckIns(db) }
        migrator.registerMigration("nativeDotProfileV26") { db in try NativeDotProfileStore.migrate(db) }
        migrator.registerMigration("nativeCompanionOriginsV32") { db in try Self.migrateCompanionOrigins(db) }
        migrator.registerMigration("nativeEffectLedgerV29") { db in try NativeEffectLedgerStore.migrate(db) }
        migrator.registerMigration("nativeTaskDecisionChoicesV33") { db in try Self.migrateTaskDecisionChoices(db) }
        migrator.registerMigration("nativePreferencesV34") { db in try NativePreferenceStore.migrate(db) }
        migrator.registerMigration("nativeRuleRecordsV35") { db in try NativeRuleRecordStore.migrate(db) }
        migrator.registerMigration("nativeRuleActionsV36") { db in try NativeRuleRecordStore.migrateActions(db) }
        migrator.registerMigration("nativeRuleCardsV37") { db in try NativeRuleRecordStore.migrateCards(db); try NativeRuleRecordStore.migratePrefixes(db) }
        migrator.registerMigration("nativeRuleOffersV38") { db in try RuleOfferStore.migrate(db) }
        migrator.registerMigration(NativeEffectLedgerStore.turnsMigration) { db in try NativeEffectLedgerStore.migrateTurns(db) }
        migrator.registerMigration(NativeTaskDelivery.migration) { db in try NativeTaskDelivery.migrate(db) }
        migrator.registerMigration(MessageReactionStore.migration) { db in try MessageReactionStore.migrate(db) }
        migrator.registerMigration(NativeInstructionUseStore.migration) { db in try NativeInstructionUseStore.migrate(db) }
        migrator.registerMigration(NativeTaskStore.pauseMigration) { db in try NativeTaskStore.migratePause(db) }
        migrator.registerMigration(Self.generationDetailMigration) { db in try Self.migrateGenerationDetail(db) }
        migrator.registerMigration("dshSnapshotsV45") { db in try NativeDSHStateStore.migrate(db) }
        migrator.registerMigration(NativeRuleRecordStore.serviceRulesMigration) { db in try NativeRuleRecordStore.migrateServiceRules(db) }
        migrator.registerMigration(NativePreferenceStore.wordsMigration) { db in try NativePreferenceStore.migrateWords(db) }
        migrator.registerMigration(NativeRuleRecordStore.toolNamesMigration) { db in try NativeRuleRecordStore.migrateToolNames(db) }
        migrator.registerMigration(NativeScheduleStore.projectMigration) { db in try NativeScheduleStore.migrateProject(db) }
        migrator.registerMigration(NativeScheduleStore.updatedMigration) { db in try NativeScheduleStore.migrateUpdated(db) }
        migrator.registerMigration(NativeChatCheckpointStore.migration) { db in try NativeChatCheckpointStore.migrate(db) }
        migrator.registerMigration(NativeChatCheckpointStore.clearedMigration) { db in try NativeChatCheckpointStore.migrateCleared(db) }
        migrator.registerMigration(NativeDocumentHoldStore.migration) { db in try NativeDocumentHoldStore.migrate(db) }
        migrator.registerMigration(NativeRuleRecordStore.documentsMigration) { db in try NativeRuleRecordStore.migrateDocuments(db) }
        return migrator
    }

    private func migrate() throws {
        try Self.migrator().migrate(database)
    }

    private func recoverInterruptedMessages() throws {
        try database.write { db in
            try Self.recoverConversationTurns(db)
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, tool_activity_json
                FROM messages
                WHERE state = 'streaming' AND tool_activity_json IS NOT NULL
                    AND id NOT IN (SELECT assistant_message_id FROM native_conversation_turns WHERE state IN ('pending', 'running'))
                """)
            for row in rows {
                guard let id: String = row["id"],
                      let raw: String = row["tool_activity_json"],
                      let data = raw.data(using: .utf8),
                      var activities = try? JSONDecoder().decode([NativeToolActivity].self, from: data) else { continue }
                for index in activities.indices where activities[index].state == .pending {
                    activities[index].state = .failed
                    activities[index].result = "{\"error\":\"The tool call was interrupted when Tandem closed\"}"
                }
                let recovered = String(decoding: try JSONEncoder().encode(activities), as: UTF8.self)
                try db.execute(
                    sql: "UPDATE messages SET tool_activity_json = ? WHERE id = ?",
                    arguments: [recovered, id])
            }
            try db.execute(sql: """
                UPDATE messages
                SET state = 'interrupted',
                    failure = COALESCE(failure, 'The response was interrupted when Tandem closed')
                WHERE state = 'streaming'
                    AND id NOT IN (SELECT assistant_message_id FROM native_conversation_turns WHERE state IN ('pending', 'running'))
                """)
        }
    }

    func listConversations() throws -> [Conversation] {
        try database.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, title, created_at, updated_at, pinned, memory_excluded, origin_type, origin_id, instructions, grounding_json, session_mode, title_source, grants_json, rules_json, project_id
                FROM conversations
                ORDER BY pinned DESC, updated_at DESC
                """).map(Self.decodeConversation)
        }
    }


    func conversation(originType: String, originID: String) throws -> Conversation? {
        try database.read { db in
            try Row.fetchOne(db, sql: """
                SELECT id, title, created_at, updated_at, pinned, memory_excluded, origin_type, origin_id, instructions, grounding_json, session_mode, title_source, grants_json, rules_json, project_id
                FROM conversations
                WHERE origin_type = ? AND origin_id = ?
                """, arguments: [originType, originID]).map(Self.decodeConversation)
        }
    }

    func createOriginConversation(_ conversation: Conversation, seed: Message) throws {
        let metadata = Self.metadataJSON(for: seed)
        try database.write { db in
            try db.execute(sql: """
                INSERT INTO conversations
                    (id, title, created_at, updated_at, pinned, memory_excluded, origin_type, origin_id, instructions, grounding_json, title_source, project_id)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [
                    conversation.id,
                    conversation.title,
                    conversation.createdAt.timeIntervalSince1970,
                    conversation.updatedAt.timeIntervalSince1970,
                    conversation.pinned,
                    conversation.memoryExcluded,
                    conversation.originType,
                    conversation.originID,
                    conversation.instructions,
                    KnowledgeGrounding.encodeSelection(conversation.grounding),
                    conversation.titleSource.rawValue,
                    conversation.projectID,
                ])
            try db.execute(sql: """
                INSERT INTO messages
                    (id, conversation_id, ordinal, role, content, created_at, state,
                     failure, model_id, tool_activity_json, content_type, metadata_json,
                     attachments_json, route_json)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [
                    seed.id.uuidString,
                    conversation.id,
                    0,
                    seed.role.rawValue,
                    seed.text,
                    seed.createdAt.timeIntervalSince1970,
                    seed.state.rawValue,
                    seed.failure,
                    seed.modelID,
                    nil,
                    seed.contentType.rawValue,
                    metadata,
                    Self.attachmentsJSON(for: seed),
                    Self.routeJSON(for: seed),
                ])
        }
    }

    func messages(conversationID: String) throws -> [Message] {
        try database.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, role, content, created_at, state, failure, model_id,
                       tool_activity_json, content_type, metadata_json, attachments_json,
                       route_json, sources_json, spoken_text, display_blocks_json
                FROM messages
                WHERE conversation_id = ?
                ORDER BY ordinal ASC
                """, arguments: [conversationID])
            return Self.markingAnsweredAsks(Self.markingScheduledResults(Self.decodeMessages(rows), db))
        }
    }

    func recentMessages(conversationID: String, limit: Int) throws -> [Message] {
        guard limit > 0 else { return [] }
        return try database.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, role, content, created_at, state, failure, model_id,
                       tool_activity_json, content_type, metadata_json, attachments_json,
                       route_json, sources_json, spoken_text, display_blocks_json
                FROM (
                    SELECT id, role, content, created_at, state, failure, model_id,
                           tool_activity_json, content_type, metadata_json, attachments_json,
                           route_json, sources_json, spoken_text, display_blocks_json, ordinal
                    FROM messages
                    WHERE conversation_id = ?
                    ORDER BY ordinal DESC
                    LIMIT ?
                )
                ORDER BY ordinal ASC
                """, arguments: [conversationID, limit])
            return Self.markingAnsweredAsks(Self.markingScheduledResults(Self.decodeMessages(rows), db))
        }
    }

    func saveConversation(_ conversation: Conversation) throws {
        try database.write { db in try Self.saveConversation(conversation, db: db) }
    }

    static func saveConversation(_ conversation: Conversation, db: Database) throws {
            try db.execute(sql: """
                INSERT INTO conversations
                    (id, title, created_at, updated_at, pinned, memory_excluded, origin_type, origin_id, instructions, grounding_json, session_mode, title_source, grants_json, rules_json, project_id)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    title = excluded.title,
                    title_source = excluded.title_source,
                    updated_at = excluded.updated_at,
                    pinned = excluded.pinned,
                    memory_excluded = excluded.memory_excluded,
                    instructions = excluded.instructions,
                    grounding_json = excluded.grounding_json,
                    session_mode = excluded.session_mode,
                    grants_json = excluded.grants_json,
                    rules_json = excluded.rules_json,
                    project_id = excluded.project_id
                """, arguments: [
                    conversation.id,
                    conversation.title,
                    conversation.createdAt.timeIntervalSince1970,
                    conversation.updatedAt.timeIntervalSince1970,
                    conversation.pinned,
                    conversation.memoryExcluded,
                    conversation.originType,
                    conversation.originID,
                    conversation.instructions,
                    KnowledgeGrounding.encodeSelection(conversation.grounding),
                    conversation.mode.rawValue,
                    conversation.titleSource.rawValue,
                    FolderGrant.encode(conversation.grants),
                    NativeConversationRules.encode(conversation.rules),
                    conversation.projectID,
                ])
    }

    func saveMessage(_ message: Message, conversationID: String, ordinal: Int) throws {
        try database.write { db in
            try Self.saveMessage(message, conversationID: conversationID, ordinal: ordinal, db: db)
        }
    }

    func postScheduleCheckIn(_ message: Message, conversationID: String, runID: String, key: String, referenceID: UUID, decisionID: String) throws -> Bool {
        try database.write { db in
            guard let snapshot = try Self.readTaskProjection(db, id: referenceID)?.snapshot,
                  snapshot.state == .needsDecision, snapshot.decision?.id == decisionID else { return false }
            guard try NativeScheduleStore.claimCheckIn(db, runID: runID, key: key) else { return false }
            let ordinal = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM messages WHERE conversation_id = ?", arguments: [conversationID]) ?? 0
            try Self.saveMessage(message, conversationID: conversationID, ordinal: ordinal, db: db)
            try db.execute(sql: "INSERT OR REPLACE INTO native_task_card_mirrors(message_id, reference_id, conversation_id) VALUES(?, ?, ?)",
                           arguments: [message.id.uuidString, referenceID.uuidString, conversationID])
            return true
        }
    }

    func claimScheduleCheckIn(runID: String, key: String, referenceID: UUID, decisionID: String) throws -> Bool {
        try database.write { db in
            guard let snapshot = try Self.readTaskProjection(db, id: referenceID)?.snapshot,
                  snapshot.state == .needsDecision, snapshot.decision?.id == decisionID else { return false }
            return try NativeScheduleStore.claimCheckIn(db, runID: runID, key: key)
        }
    }

    func appendDisplayBlock(_ block: NativeDisplayBlock, messageID: UUID) throws -> [NativeDisplayBlock]? {
        try database.write { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT display_blocks_json FROM messages WHERE id = ?", arguments: [messageID.uuidString]) else { return nil }
            let bytes: Data? = row["display_blocks_json"]
            var blocks = try bytes.map { try JSONDecoder().decode([NativeDisplayBlock].self, from: $0) } ?? []
            if !blocks.contains(where: { $0.id == block.id }) { blocks.append(block) }
            try db.execute(sql: "UPDATE messages SET display_blocks_json = ? WHERE id = ?", arguments: [try nativeTaskEncoded(blocks), messageID.uuidString])
            return blocks
        }
    }

    func replaceDisplayBlock(_ block: NativeDisplayBlock, messageID: UUID) throws -> [NativeDisplayBlock]? {
        try database.write { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT display_blocks_json FROM messages WHERE id = ?", arguments: [messageID.uuidString]) else { return nil }
            let bytes: Data? = row["display_blocks_json"]
            var blocks = try bytes.map { try JSONDecoder().decode([NativeDisplayBlock].self, from: $0) } ?? []
            guard let index = blocks.firstIndex(where: { $0.id == block.id }) else { return nil }
            blocks[index] = block
            try db.execute(sql: "UPDATE messages SET display_blocks_json = ? WHERE id = ?", arguments: [try nativeTaskEncoded(blocks), messageID.uuidString])
            return blocks
        }
    }

    static func saveMessage(_ message: Message, conversationID: String, ordinal: Int, db: Database) throws {
        let activityJSON: String?
        if message.toolActivities.isEmpty {
            activityJSON = nil
        } else {
            activityJSON = String(decoding: try JSONEncoder().encode(message.toolActivities), as: UTF8.self)
        }
        let metadata = Self.metadataJSON(for: message)
            try db.execute(sql: """
                INSERT INTO messages
                    (id, conversation_id, ordinal, role, content, created_at, state,
                     failure, model_id, tool_activity_json, content_type, metadata_json,
                     attachments_json, route_json, sources_json, spoken_text, display_blocks_json)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    content = excluded.content,
                    state = excluded.state,
                    failure = excluded.failure,
                    model_id = excluded.model_id,
                    tool_activity_json = excluded.tool_activity_json,
                    content_type = excluded.content_type,
                    metadata_json = excluded.metadata_json,
                    attachments_json = excluded.attachments_json,
                    route_json = excluded.route_json,
                    sources_json = excluded.sources_json,
                    spoken_text = excluded.spoken_text
                """, arguments: [
                    message.id.uuidString,
                    conversationID,
                    ordinal,
                    message.role.rawValue,
                    message.text,
                    message.createdAt.timeIntervalSince1970,
                    message.state.rawValue,
                    message.failure,
                    message.modelID,
                    activityJSON,
                    message.contentType.rawValue,
                    metadata,
                    Self.attachmentsJSON(for: message),
                    Self.routeJSON(for: message),
                    Self.sourcesJSON(for: message),
                    message.role == .assistant ? (message.spokenText ?? message.text) : nil,
                    try nativeTaskEncoded(message.displayBlocks),
                ])
    }

    func deleteConversation(_ id: String) throws {
        try database.write { db in
            try Self.detachTasks(db, conversationID: id)
            try db.execute(sql: "DELETE FROM conversations WHERE id = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM native_rule_offers WHERE conversation_id = ? AND conversation_id != ''", arguments: [id])
            try NativeInstructionUseStore.remove(db, conversationID: id)
        }
    }

    func referencedAttachmentFileNames() throws -> Set<String> {
        try database.read { db in
            let rows = try Row.fetchAll(
                db, sql: "SELECT attachments_json FROM messages WHERE attachments_json IS NOT NULL")
            var names: Set<String> = []
            for row in rows {
                let attachments = Self.decode(
                    row["attachments_json"] as String?, as: [MessageAttachment].self) ?? []
                for attachment in attachments {
                    if let fileName = attachment.fileName { names.insert(fileName) }
                }
            }
            names.formUnion(try String.fetchAll(db, sql: "SELECT file_name FROM artifact_versions"))
            return names
        }
    }

    func strictReferencedAttachmentFileNames() throws -> Set<String> {
        try database.read { db in
            let rows = try Row.fetchAll(
                db, sql: "SELECT attachments_json FROM messages WHERE attachments_json IS NOT NULL")
            var names: Set<String> = []
            for row in rows {
                guard let raw = row["attachments_json"] as String?, let data = raw.data(using: .utf8) else {
                    throw UnreadableAttachmentRecord()
                }
                let attachments = try JSONDecoder().decode([MessageAttachment].self, from: data)
                for attachment in attachments {
                    if let fileName = attachment.fileName { names.insert(fileName) }
                }
            }
            names.formUnion(try String.fetchAll(db, sql: "SELECT file_name FROM artifact_versions"))
            return names
        }
    }

    struct UnreadableAttachmentRecord: Error {}

    func allMemories() throws -> [NativeMemoryRecord] {
        try database.read { db in
            try Row.fetchAll(db, sql: "SELECT record_json FROM native_memories ORDER BY updated_at DESC, id ASC")
                .compactMap { row in Self.decode(row["record_json"], as: NativeMemoryRecord.self) }
        }
    }

    func approvedMemories() throws -> [NativeMemoryRecord] {
        try database.read { db in
            try Row.fetchAll(db, sql: """
                SELECT record_json FROM native_memories
                WHERE status = 'approved'
                ORDER BY updated_at DESC, id ASC
                """).compactMap { row in Self.decode(row["record_json"], as: NativeMemoryRecord.self) }
        }
    }

    func pendingProposals() throws -> [NativeMemoryProposal] {
        try database.read { db in
            try Row.fetchAll(db, sql: """
                SELECT proposal_json FROM native_memory_proposals
                WHERE status = 'pending'
                ORDER BY created_at ASC, id ASC
                """).compactMap { row in Self.decode(row["proposal_json"], as: NativeMemoryProposal.self) }
        }
    }

    func saveMemory(
        _ memory: NativeMemoryRecord, decision: NativeMemoryDecision, note: String, expected: NativeMemoryRecord? = nil
    ) throws {
        guard memory.durability == .durable || memory.expiry != nil else {
            throw NSError(domain: "NativeMemory", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "A memory that ends needs an end date"])
        }
        guard NativeMemorySafety.recordIsSafe(memory) else {
            throw NSError(domain: "NativeMemory", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "Memory cannot store credentials or secrets"])
        }
        try database.write { db in
            if try memory.domainEntityID != nil || (String.fetchOne(db,
                sql: "SELECT json_extract(record_json, '$.domainEntityID') FROM native_memories WHERE id = ?",
                arguments: [memory.id])) != nil { throw NativeDomainError.changed }
            if let expected {
                guard let json = try String.fetchOne(db, sql: "SELECT record_json FROM native_memories WHERE id = ?", arguments: [memory.id]),
                      Self.decode(json, as: NativeMemoryRecord.self) == expected else { throw NativeMemoryEvidenceError.changed }
            }
            let exists = try Bool.fetchOne(
                db, sql: "SELECT EXISTS(SELECT 1 FROM native_memories WHERE id = ?)",
                arguments: [memory.id]) ?? false
            let approvedCount = try Int.fetchOne(
                db, sql: "SELECT COUNT(*) FROM native_memories WHERE status = 'approved'") ?? 0
            if memory.status == .approved, !exists, approvedCount >= NativeMemoryRecall.capacity {
                throw NSError(domain: "NativeMemory", code: 4,
                              userInfo: [NSLocalizedDescriptionKey: MemoryScreenCopy.fullSummary])
            }
            if try String.fetchOne(db, sql: "SELECT status FROM native_memories WHERE id = ?", arguments: [memory.id]) == "deleted" {
                throw NativeMemoryEvidenceError.removed
            }
            if let json = try String.fetchOne(db, sql: "SELECT record_json FROM native_memories WHERE id = ?", arguments: [memory.id]),
               let current = Self.decode(json, as: NativeMemoryRecord.self), current != memory,
               expected == nil { throw NativeMemoryEvidenceError.changed }
            try Self.writeMemory(memory, db: db)
            try Self.preserveMemoryEvidence(memory, db: db)
            try Self.writeChange(
                NativeMemoryChange(
                    id: UUID().uuidString, memoryID: memory.id, proposalID: nil,
                    decision: decision, note: note, createdAt: Date()), db: db)
        }
    }

    func saveProposal(_ proposal: NativeMemoryProposal) throws {
        guard proposal.domain == nil else { throw NativeDomainError.invalid }
        guard proposal.durability == .durable || proposal.expiry != nil else {
            throw NSError(domain: "NativeMemory", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "A suggestion that ends needs an end date"])
        }
        guard NativeMemorySafety.proposalIsSafe(proposal) else {
            throw NSError(domain: "NativeMemory", code: 5,
                          userInfo: [NSLocalizedDescriptionKey: "Suggested memories can't hold passwords or secrets"])
        }
        let raw = try Self.encode(proposal)
        let targets = try Self.encode(proposal.targetIDs)
        try database.write { db in
            if try String.fetchOne(db, sql: "SELECT json_extract(proposal_json, '$.domain') FROM native_memory_proposals WHERE id = ?", arguments: [proposal.id]) != nil {
                throw NativeDomainError.changed
            }
            try db.execute(sql: """
                INSERT INTO native_memory_proposals
                    (id, kind, status, target_ids_json, source_conversation_id,
                     source_message_id, created_at, proposal_json)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    kind = excluded.kind,
                    status = excluded.status,
                    target_ids_json = excluded.target_ids_json,
                    proposal_json = excluded.proposal_json
                """, arguments: [
                    proposal.id, proposal.kind.rawValue, proposal.status.rawValue, targets,
                    proposal.sourceConversationID, proposal.sourceMessageID,
                    proposal.createdAt.timeIntervalSince1970, raw,
                ])
        }
    }

    func refreshPendingProposal(_ proposal: NativeMemoryProposal, replacing version: String?) throws -> Bool {
        guard proposal.domain == nil, proposal.status == .pending, NativeMemorySafety.proposalIsSafe(proposal) else { return false }
        return try database.write { db in
            guard let raw = try String.fetchOne(db, sql: "SELECT proposal_json FROM native_memory_proposals WHERE id = ? AND status = 'pending'",
                    arguments: [proposal.id]),
                  let stored = Self.decode(raw, as: NativeMemoryProposal.self),
                  stored.status == .pending, stored.domain == nil, stored.sourceVersion == version else { return false }
            try db.execute(sql: "UPDATE native_memory_proposals SET proposal_json = ? WHERE id = ? AND status = 'pending'",
                arguments: [try Self.encode(proposal), proposal.id])
            return true
        }
    }

    func decideProposal(
        _ id: String, status: NativeMemoryProposalStatus, note: String, memoryID: String?
    ) throws {
        try database.write { db in
            guard let row = try Row.fetchOne(
                db, sql: "SELECT proposal_json FROM native_memory_proposals WHERE id = ?", arguments: [id]),
                  var proposal = Self.decode(row["proposal_json"], as: NativeMemoryProposal.self) else { return }
            if proposal.domain != nil {
                guard status == .dismissed, proposal.status == .pending else { throw NativeDomainError.changed }
            }
            proposal.status = status
            try db.execute(
                sql: "UPDATE native_memory_proposals SET status = ?, proposal_json = ? WHERE id = ?",
                arguments: [status.rawValue, try Self.encode(proposal), id])
            if proposal.domain != nil { try Self.releaseDomainDependents(db: db) }
            try Self.writeChange(
                NativeMemoryChange(
                    id: UUID().uuidString, memoryID: memoryID ?? proposal.targetIDs.first, proposalID: id,
                    decision: status == .accepted ? .accepted : .dismissed,
                    note: note, createdAt: Date()), db: db)
        }
    }

    func deleteMemory(_ id: String, note: String) throws {
        try database.write { db in
            guard let row = try Row.fetchOne(
                db, sql: "SELECT record_json FROM native_memories WHERE id = ?", arguments: [id]),
                  var memory = Self.decode(row["record_json"], as: NativeMemoryRecord.self) else { return }
            try Self.redactDomainMemory(id, db: db)
            memory.status = .deleted
            memory.domainEntityID = nil
            memory.domainRevision = nil
            memory.title = "Removed memory"
            memory.summary = ""
            memory.details = []
            memory.sourceConversationID = nil
            memory.sourceMessageID = nil
            memory.embedding = nil
            memory.updatedAt = Date()
            try Self.writeMemory(memory, db: db)
            try db.execute(sql: "DELETE FROM native_memory_revisions WHERE memory_id = ?", arguments: [id])
            try Self.writeChange(
                NativeMemoryChange(
                    id: UUID().uuidString, memoryID: id, proposalID: nil,
                    decision: .deleted, note: note, createdAt: Date()), db: db)
        }
    }

    func memoryChanges(limit: Int) throws -> [NativeMemoryChange] {
        try database.read { db in
            try Row.fetchAll(db, sql: """
                SELECT change_json FROM native_memory_changes
                ORDER BY created_at DESC, id ASC
                LIMIT ?
                """, arguments: [limit])
                .compactMap { row in Self.decode(row["change_json"], as: NativeMemoryChange.self) }
        }
    }

    func promptProfiles() throws -> [PromptProfile] {
        try database.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, name, scope, content, created_at, updated_at
                FROM prompt_profiles
                ORDER BY created_at ASC, id ASC
                """).compactMap(Self.decodeProfile)
        }
    }

    func promptProfile(_ id: String) throws -> PromptProfile? {
        try database.read { db in
            try Row.fetchOne(db, sql: """
                SELECT id, name, scope, content, created_at, updated_at
                FROM prompt_profiles
                WHERE id = ?
                """, arguments: [id]).flatMap(Self.decodeProfile)
        }
    }

    func savePromptProfile(_ profile: PromptProfile) throws {
        try NativePromptValidation.validate(name: profile.name, content: profile.content)
        try writePromptProfile(profile)
    }

    func migratePromptProfile(_ profile: PromptProfile) throws {
        try writePromptProfile(profile)
    }

    private func writePromptProfile(_ profile: PromptProfile) throws {
        try database.write { db in
            try db.execute(sql: """
                INSERT INTO prompt_profiles (id, name, scope, content, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name,
                    scope = excluded.scope,
                    content = excluded.content,
                    updated_at = excluded.updated_at
                """, arguments: [
                    profile.id, profile.name, profile.scope.rawValue, profile.content,
                    profile.createdAt.timeIntervalSince1970,
                    profile.updatedAt.timeIntervalSince1970,
                ])
            try Self.snapshotRevision(entityID: profile.id, content: profile.content, db: db)
        }
    }

    func deletePromptProfile(_ id: String) throws {
        try database.write { db in
            try db.execute(sql: "DELETE FROM prompt_profiles WHERE id = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM prompt_revisions WHERE entity_id = ?", arguments: [id])
        }
    }

    func reusablePrompts() throws -> [ReusablePrompt] {
        try database.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, name, content, created_at, updated_at
                FROM reusable_prompts
                ORDER BY name COLLATE NOCASE ASC, id ASC
                """).map { row in
                ReusablePrompt(
                    id: row["id"], name: row["name"], content: row["content"],
                    createdAt: Date(timeIntervalSince1970: row["created_at"]),
                    updatedAt: Date(timeIntervalSince1970: row["updated_at"]))
            }
        }
    }

    func saveReusablePrompt(_ prompt: ReusablePrompt) throws {
        try NativePromptValidation.validate(name: prompt.name, content: prompt.content)
        try database.write { db in
            try db.execute(sql: """
                INSERT INTO reusable_prompts (id, name, content, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name,
                    content = excluded.content,
                    updated_at = excluded.updated_at
                """, arguments: [
                    prompt.id, prompt.name, prompt.content,
                    prompt.createdAt.timeIntervalSince1970,
                    prompt.updatedAt.timeIntervalSince1970,
                ])
            try Self.snapshotRevision(entityID: prompt.id, content: prompt.content, db: db)
        }
    }

    func deleteReusablePrompt(_ id: String) throws {
        try database.write { db in
            try db.execute(sql: "DELETE FROM reusable_prompts WHERE id = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM prompt_revisions WHERE entity_id = ?", arguments: [id])
        }
    }

    func promptRevisions(entityID: String) throws -> [PromptRevision] {
        try database.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, entity_id, content, created_at
                FROM prompt_revisions
                WHERE entity_id = ?
                ORDER BY created_at DESC, id DESC
                """, arguments: [entityID]).map { row in
                PromptRevision(
                    id: row["id"], entityID: row["entity_id"], content: row["content"],
                    createdAt: Date(timeIntervalSince1970: row["created_at"]))
            }
        }
    }

    func restorePromptRevision(_ revisionID: String) throws -> PromptRevision? {
        try database.write { db in
            guard let row = try Row.fetchOne(db, sql: """
                SELECT id, entity_id, content, created_at
                FROM prompt_revisions
                WHERE id = ?
                """, arguments: [revisionID]) else { return nil }
            let revision = PromptRevision(
                id: row["id"], entityID: row["entity_id"], content: row["content"],
                createdAt: Date(timeIntervalSince1970: row["created_at"]))
            let now = Date().timeIntervalSince1970
            let profileUpdated = try Bool.fetchOne(db, sql: """
                SELECT EXISTS(SELECT 1 FROM prompt_profiles WHERE id = ?)
                """, arguments: [revision.entityID]) ?? false
            if profileUpdated {
                try db.execute(sql: """
                    UPDATE prompt_profiles SET content = ?, updated_at = ? WHERE id = ?
                    """, arguments: [revision.content, now, revision.entityID])
            } else {
                let reusableUpdated = try Bool.fetchOne(db, sql: """
                    SELECT EXISTS(SELECT 1 FROM reusable_prompts WHERE id = ?)
                    """, arguments: [revision.entityID]) ?? false
                guard reusableUpdated else { return nil }
                try db.execute(sql: """
                    UPDATE reusable_prompts SET content = ?, updated_at = ? WHERE id = ?
                    """, arguments: [revision.content, now, revision.entityID])
            }
            try Self.snapshotRevision(entityID: revision.entityID, content: revision.content, db: db)
            return revision
        }
    }

    private static let promptRevisionKeep = 50

    private static func snapshotRevision(entityID: String, content: String, db: Database) throws {
        let latest = try String.fetchOne(db, sql: """
            SELECT content FROM prompt_revisions
            WHERE entity_id = ?
            ORDER BY created_at DESC, id DESC
            LIMIT 1
            """, arguments: [entityID])
        guard latest != content else { return }
        try db.execute(sql: """
            INSERT INTO prompt_revisions (id, entity_id, content, created_at)
            VALUES (?, ?, ?, ?)
            """, arguments: [UUID().uuidString, entityID, content, Date().timeIntervalSince1970])
        try db.execute(sql: """
            DELETE FROM prompt_revisions
            WHERE entity_id = ? AND id NOT IN (
                SELECT id FROM prompt_revisions
                WHERE entity_id = ?
                ORDER BY created_at DESC, id DESC
                LIMIT ?
            )
            """, arguments: [entityID, entityID, promptRevisionKeep])
    }

    private static func decodeProfile(_ row: Row) -> PromptProfile? {
        guard let scope = PromptScope(rawValue: row["scope"]) else { return nil }
        return PromptProfile(
            id: row["id"], name: row["name"], scope: scope, content: row["content"],
            createdAt: Date(timeIntervalSince1970: row["created_at"]),
            updatedAt: Date(timeIntervalSince1970: row["updated_at"]))
    }

    static func writeMemory(_ memory: NativeMemoryRecord, db: Database) throws {
        try db.execute(sql: """
            INSERT INTO native_memories
                (id, title, summary, details_json, library_group, category, bank,
                 durability, expiry, status, embedding_json, embedding_state,
                 source_conversation_id, source_message_id, created_at, updated_at, record_json)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                title = excluded.title,
                summary = excluded.summary,
                details_json = excluded.details_json,
                library_group = excluded.library_group,
                category = excluded.category,
                bank = excluded.bank,
                durability = excluded.durability,
                expiry = excluded.expiry,
                status = excluded.status,
                embedding_json = excluded.embedding_json,
                embedding_state = excluded.embedding_state,
                source_conversation_id = excluded.source_conversation_id,
                source_message_id = excluded.source_message_id,
                updated_at = excluded.updated_at,
                record_json = excluded.record_json
            """, arguments: [
                memory.id, memory.title, memory.summary, try encode(memory.details),
                memory.group.rawValue, memory.category.rawValue, memory.bank,
                memory.durability.rawValue, memory.expiry?.timeIntervalSince1970,
                memory.status.rawValue, try memory.embedding.map(encode),
                memory.embeddingState.rawValue, memory.sourceConversationID,
                memory.sourceMessageID, memory.createdAt.timeIntervalSince1970,
                memory.updatedAt.timeIntervalSince1970, try encode(memory),
            ])
    }

    static func writeChange(_ change: NativeMemoryChange, db: Database) throws {
        try db.execute(sql: """
            INSERT INTO native_memory_changes
                (id, memory_id, proposal_id, decision, note, created_at, change_json)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """, arguments: [
                change.id, change.memoryID, change.proposalID, change.decision.rawValue,
                change.note, change.createdAt.timeIntervalSince1970, try encode(change),
            ])
    }

    private static func encode<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    static func markingAnsweredAsks(_ messages: [Message]) -> [Message] {
        var marked = messages
        var reply: String?
        for index in marked.indices.reversed() {
            if marked[index].role == .user {
                reply = marked[index].text
            } else if marked[index].ask != nil, let reply {
                marked[index].answered = true
                marked[index].answerText = reply
            }
        }
        return marked
    }

    static func markingScheduledResults(_ messages: [Message], _ db: Database) -> [Message] {
        messages.map { message in
            guard message.displayBlocks.contains(where: { if case .artifact(let artifact) = $0 { artifact.scheduled == nil } else { false } }),
                  let referenceID = message.delivery?.referenceID, let id = UUID(uuidString: referenceID),
                  let reference = try? readTaskReference(db, id: id), reference.request.scheduleID != nil else { return message }
            var marked = message
            marked.displayBlocks = message.displayBlocks.map { block in
                guard case .artifact(var artifact) = block, artifact.scheduled == nil else { return block }
                artifact.scheduled = true
                return .artifact(artifact)
            }
            return marked
        }
    }

    static func decodeMessages(_ rows: [Row]) -> [Message] {
        rows.compactMap { row in
            guard let id = UUID(uuidString: row["id"]),
                  let role = Message.Role(rawValue: row["role"]),
                  let state = MessageState(rawValue: row["state"]) else { return nil }
            let activityData: Data? = (row["tool_activity_json"] as String?).flatMap { $0.data(using: .utf8) }
            let activities = activityData.flatMap {
                try? JSONDecoder().decode([NativeToolActivity].self, from: $0)
            } ?? []
            let contentType = MessageContentType(rawValue: (row["content_type"] as String?) ?? "text") ?? .text
            let attachments = decode(row["attachments_json"] as String?, as: [MessageAttachment].self) ?? []
            var message = Message(
                id: id, role: role, text: row["content"],
                createdAt: Date(timeIntervalSince1970: row["created_at"]),
                state: state, failure: row["failure"], modelID: row["model_id"],
                attachments: attachments, toolActivities: activities, contentType: contentType,
                routeNote: decode(row["route_json"] as String?, as: MessageRouteNote.self))
            message.spokenText = row["spoken_text"]
            if let blocks: Data = row["display_blocks_json"] {
                message.displayBlocks = (try? JSONDecoder().decode([NativeDisplayBlock].self, from: blocks)) ?? []
            }
            if let sources = decode(row["sources_json"] as String?, as: [PulseSource].self),
               !sources.isEmpty {
                message.sources = sources
            }
            if contentType == .pulseCard,
               let raw: String = row["metadata_json"],
               let snapshot = PulseCardSnapshot.decode(raw) {
                let card = snapshot.card()
                message.pulse = card
                message.sources = card.sourceList
            }
            if contentType == .deliveredResult || contentType == .deliveredLine,
               let raw: String = row["metadata_json"] {
                message.delivery = try? JSONDecoder().decode(NativeDeliveredMessage.self, from: Data(raw.utf8))
            }
            if role == .assistant, contentType == .text,
               let raw: String = row["metadata_json"],
               let saved = try? JSONDecoder().decode(SavedAsk.self, from: Data(raw.utf8)) {
                message.ask = saved.ask
            }
            return message
        }
    }

    private static func metadataJSON(for message: Message) -> String? {
        if let delivery = message.delivery, message.contentType == .deliveredResult || message.contentType == .deliveredLine {
            return (try? nativeTaskEncoded(delivery)).map { String(decoding: $0, as: UTF8.self) }
        }
        if message.contentType == .pulseCard {
            guard let card = message.pulse else { return nil }
            return PulseCardSnapshot(card: card, capturedAt: message.createdAt).encodedJSON()
        }
        guard message.role == .assistant, message.contentType == .text,
              let ask = message.ask else { return nil }
        return try? encode(SavedAsk(ask: ask))
    }

    private struct SavedAsk: Codable {
        let ask: VeraAsk
    }

    private static func attachmentsJSON(for message: Message) -> String? {
        let persistable = message.attachments.filter { $0.fileName != nil }
        guard !persistable.isEmpty else { return nil }
        return try? encode(persistable)
    }

    private static func routeJSON(for message: Message) -> String? {
        guard let note = message.routeNote else { return nil }
        return try? encode(note)
    }

    private static func sourcesJSON(for message: Message) -> String? {
        guard message.contentType != .pulseCard, !message.sources.isEmpty else { return nil }
        return try? encode(message.sources)
    }

    private static func decodeConversation(_ row: Row) -> Conversation {
        Conversation(
            id: row["id"],
            title: row["title"],
            messages: [],
            createdAt: Date(timeIntervalSince1970: row["created_at"]),
            updatedAt: Date(timeIntervalSince1970: row["updated_at"]),
            isPersisted: true,
            pinned: row["pinned"],
            memoryExcluded: row["memory_excluded"],
            originType: row["origin_type"],
            originID: row["origin_id"],
            instructions: row["instructions"],
            grounding: KnowledgeGrounding.decodeSelection(row["grounding_json"]),
            mode: NativeSessionMode(rawValue: row["session_mode"] ?? "chat") ?? .chat,
            titleSource: ConversationTitleSource(rawValue: row["title_source"] ?? "fallback") ?? .fallback,
            grants: FolderGrant.decode(row["grants_json"]),
            rules: NativeConversationRules.decode(row["rules_json"]),
            projectID: row["project_id"])
    }

    private static func decode<T: Decodable>(_ raw: String?, as type: T.Type) -> T? {
        guard let raw, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

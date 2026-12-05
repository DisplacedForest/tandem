import AppKit
import SwiftUI

final class RealMemoryShotWire: URLProtocol, @unchecked Sendable {
    enum Mode { case reachable, unreachable, waiting, serverError }
    nonisolated(unsafe) static var mode = Mode.reachable

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        switch Self.mode {
        case .waiting: return
        case .unreachable:
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost, userInfo: [
                NSLocalizedDescriptionKey: "Could not connect to the server.", NSURLErrorFailingURLErrorKey: request.url as Any]))
        case .reachable, .serverError:
            let path = request.url?.path ?? ""
            let failing = Self.mode == .serverError && !path.hasSuffix("/models")
            let body: [String: Any] = failing ? ["error": ["message": "upstream command exited prematurely"]] : path.hasSuffix("/models")
                ? ["data": [["id": RealMemoryShot.extraction], ["id": RealMemoryShot.embeddings]]]
                : path.hasSuffix("/embeddings") ? ["data": [["embedding": [0.12, 0.48, 0.31, 0.77]]]]
                : ["choices": [["message": ["content": #"{"proposals":[],"domain_entries":[]}"#]]]]
            let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
            if let url = request.url, let response = HTTPURLResponse(url: url, statusCode: failing ? 500 : 200, httpVersion: "HTTP/1.1",
                                                                      headerFields: ["Content-Type": "application/json"]) {
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            }
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

@MainActor
enum RealMemoryShot {
    static let prefix = "real-memory-"
    nonisolated static let extraction = "qwen3-8b"
    nonisolated static let embeddings = "nomic-embed-text"
    static let kitchenConversation = "c3f1d7a2-5e84-4b19-9a60-2d7e8b41f0c5"
    static let kitchenMessage = UUID(uuidString: "8a2e4c91-7d35-4f0b-b6e2-91c4d05a7f13")!
    static let flightConversation = "e7b05c19-2a4d-4e6f-8c31-f95a0d2b7e48"
    static let flightMessage = UUID(uuidString: "4d9c2b7e-1f60-4a85-93de-0c7f5a1e2b96")!

    private static func day(_ text: String) -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.date(from: text) ?? Date()
    }

    private static func record(_ id: String, _ title: String, _ summary: String, _ details: [String], _ group: NativeMemoryGroup,
                               _ category: NativeMemoryCategory, _ bank: String, _ updated: String, expiry: Date? = nil,
                               conversation: String? = nil, message: UUID? = nil) -> NativeMemoryRecord {
        NativeMemoryRecord(id: id, title: title, summary: summary, details: details, group: group, category: category, bank: bank,
                           durability: expiry == nil ? .durable : .episodic, expiry: expiry, status: .approved, embedding: nil,
                           sourceConversationID: conversation, sourceMessageID: message?.uuidString,
                           createdAt: day(updated), updatedAt: day(updated))
    }

    static var library: [NativeMemoryRecord] {
        [
            record("b1e6f0a4-2c7d-4e39-8f15-a03d9c6e2b71", "Morning meetings", "Prefers meetings before 11 am",
                   ["Prefers meetings before 11 am", "Keeps Friday afternoons free for focused work"], .profile, .preference, "personal", "2026-09-14 09:20"),
            record("5c2a9e7d-8b14-4f60-a3c9-7e1d0b4f6a28", "Reply style", "Likes short answers with the main point first",
                   ["Likes short answers with the main point first", "Uses metric units"], .profile, .preference, "personal", "2026-10-02 18:05"),
            record("e4d7b2c9-0a61-4f83-9b5e-2c8f1a7d3e60", "Vegetarian", "Vegetarian, eats fish now and then",
                   ["Vegetarian, eats fish now and then", "Doesn't like cilantro"], .profile, .profile, "personal", "2026-08-21 12:40"),
            record("7a3f5d1e-9c28-4b06-8e74-d1b6a0c9f352", "Sourdough", "Keeps a rye starter and bakes on weekends",
                   ["Keeps a rye starter and bakes on weekends"], .topics, .interest, "personal", "2026-11-08 10:15"),
            record("2f8c6a0b-4d93-4e17-b5a1-6e0d9c3f7b84", "Half marathon", "Training for the Portland half marathon in May",
                   ["Training for the Portland half marathon in May", "Runs Tuesday, Thursday and Sunday"], .areas, .goal, "health", "2026-11-19 07:30"),
            record("9d1b4e7a-6c35-4f28-a0e9-3b7c5d2f8a16", "Lisbon trip", "Visiting Lisbon from March 12 to 20",
                   ["Visiting Lisbon from March 12 to 20", "Staying in Alfama"], .areas, .plan, "travel", "2026-11-25 21:10",
                   expiry: day("2027-03-21 00:00")),
            record("c6e0a3f9-1b72-4d58-9e4c-8a2f7d0b5e93", "Maya", "Sister, lives in Denver",
                   ["Sister, lives in Denver", "Birthday is June 14"], .people, .relationship, "family", "2026-07-30 16:45"),
            record("0b7d2e5c-3a96-4f41-8c0d-5f9e1b6a2c37", "Priya Raman", "Manager, prefers updates by email",
                   ["Manager, prefers updates by email", "Weekly check-in on Mondays at 10"], .people, .relationship, "work", "2026-10-27 11:00"),
            record("a5f9c1d3-7e08-4b62-9d47-1c3e6b8f0a25", "Kitchen renovation", "Redoing the kitchen this winter",
                   ["Redoing the kitchen this winter", "New cabinets and quartz counters", "Budget is about $18,000"], .projects, .project, "home",
                   "2026-11-22 19:35", conversation: kitchenConversation, message: kitchenMessage),
        ]
    }

    static var detailRecord: NativeMemoryRecord { library.first { $0.title == "Kitchen renovation" }! }

    static var suggestions: [NativeMemoryProposal] {
        let priya = library.first { $0.title == "Priya Raman" }!
        let lisbon = library.first { $0.title == "Lisbon trip" }!
        return [
            NativeMemoryProposal(id: "f2a7c0e5-9b14-4d63-8a2f-c5e1d7b30946", kind: .create, title: "Aisle seats",
                                 summary: "Asks for an aisle seat on flights", details: ["Asks for an aisle seat on flights"],
                                 group: .profile, category: .preference, bank: "travel", durability: .durable, expiry: nil, targetIDs: [],
                                 sourceConversationID: flightConversation, sourceMessageID: flightMessage.uuidString,
                                 createdAt: day("2026-11-28 08:50"), status: .pending),
            NativeMemoryProposal(id: "3e9b6d2a-0c58-4f71-b4e3-7a1d9f0c6b52", kind: .update, title: "Priya Raman",
                                 summary: "Manager, now leads the design team",
                                 details: ["Manager, now leads the design team", "Prefers updates by email", "Weekly check-in on Mondays at 10"],
                                 group: .people, category: .relationship, bank: "work", durability: .durable, expiry: nil, targetIDs: [priya.id],
                                 sourceConversationID: nil, sourceMessageID: nil, createdAt: day("2026-11-29 14:05"), status: .pending),
            NativeMemoryProposal(id: "8c4f1a7e-2d90-4b35-9e6c-0f7b3d5a1e84", kind: .expire, title: "Lisbon trip",
                                 summary: "Stop using this after the trip ends", details: ["Visiting Lisbon from March 12 to 20"],
                                 group: .areas, category: .plan, bank: "travel", durability: .episodic, expiry: day("2027-03-21 00:00"),
                                 targetIDs: [lisbon.id], sourceConversationID: nil, sourceMessageID: nil,
                                 createdAt: day("2026-11-29 14:06"), status: .pending),
        ]
    }

    static func render(view: String, to path: String, appearance: String) {
        let name = String(view.dropFirst(prefix.count))
        let known = ["approved", "suggestions", "detail", "review", "off", "unreachable", "empty", "no-match", "working", "secret", "setup", "scan-off",
                     "server-error", "suggestions-unset"]
        guard known.contains(name) else { exit(1) }
        let scheme: ColorScheme = appearance == "light" ? .light : .dark
        NSApplication.shared.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        RealMemoryShotWire.mode = name == "unreachable" ? .unreachable : name == "working" ? .waiting : name == "server-error" ? .serverError : .reachable
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("real-memory-shot-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        guard let repository = try? LocalChatRepository(inMemory: true, artifactDirectory: directory.appendingPathComponent("files"),
                                                        projectsDirectory: directory.appendingPathComponent("projects")) else { exit(1) }
        let chosenExtraction = name == "suggestions-unset" ? "" : extraction
        let settings = NativeMemorySettings(enabled: name != "off", embeddingsModel: embeddings, extractionModel: chosenExtraction, bankScope: "all",
                                            searchPastChats: name != "scan-off", generateFromChats: true)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RealMemoryShotWire.self]
        let service: NativeMemoryService? = name == "setup" ? nil : NativeMemoryService(configuration: NativeMemoryServiceConfiguration(
            baseURL: URL(string: "http://memory.example/v1")!, apiKey: nil, embeddingsModel: embeddings, extractionModel: chosenExtraction),
            session: OutboundGuard.session(configuration: configuration))
        let conversations = seedConversations(repository)
        if name != "empty" {
            for memory in library { try? repository.saveMemory(memory, decision: .accepted, note: "Approved memory proposal") }
        }
        if ["suggestions", "review"].contains(name) {
            for proposal in suggestions { try? repository.saveProposal(proposal) }
        }
        let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: repository,
                              nativeMemorySettings: settings, nativeMemoryService: service,
                              attachmentStore: NativeAttachmentStore(directory: directory.appendingPathComponent("attachments")))
        store.conversations = conversations
        store.section = .memory
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
        config.updateMemory { $0 = settings }
        store.updateNativeMemory(settings: settings, service: service)
        let width: CGFloat = 1000
        let heights: [String: CGFloat] = ["approved": 1560, "suggestions": 1900, "detail": 900, "review": 900, "empty": 1060,
                                          "off": 1560, "unreachable": 1560, "no-match": 1060, "working": 1560, "secret": 1560,
                                          "setup": 1560, "scan-off": 1560, "server-error": 1560, "suggestions-unset": 1560]
        let size = NSSize(width: width, height: heights[name] ?? 1560)
        let sheet: AnyView? = switch name {
        case "detail": AnyView(MemoryDetailView(memory: store.memoryRecords.first { $0.id == detailRecord.id } ?? detailRecord))
        case "review": store.memoryProposals.first { $0.kind == .update }.map { AnyView(MemoryProposalReviewView(proposal: $0)) }
        default: nil
        }
        let root = ZStack(alignment: .top) {
            MemoryView()
            if let sheet {
                Color.black.opacity(0.28)
                sheet
                    .background(Color(nsColor: .windowBackgroundColor))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline))
                    .shadow(color: .black.opacity(0.3), radius: 18, y: 6)
            }
        }
        .environmentObject(store).environmentObject(config)
        .environment(\.colorScheme, scheme)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .background(Theme.bg)
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(origin: .zero, size: size)
        let host = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        host.appearance = NSApplication.shared.appearance
        host.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        switch name {
        case "unreachable", "working", "setup":
            store.requestMemoryChange("Remember that my dentist moved my cleanings to Thursday mornings")
        case "secret":
            store.requestMemoryChange("Remember the garage wifi password: maple-otter-42")
        case "scan-off":
            store.scanPastChatsIfAllowed()
        case "server-error":
            Task { _ = await store.selectApprovedMemory("When are my dentist cleanings?", settings: settings, service: service) }
        case "no-match":
            type("piano lessons", into: "Search memory", in: hosting, window: host)
        default: break
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))
        hosting.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { exit(1) }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
        do { try data.write(to: AppLocations.checkedOutput(path)); print("wrote \(path)"); exit(0) }
        catch { exit(1) }
    }

    private static func seedConversations(_ repository: LocalChatRepository) -> [Conversation] {
        let kitchen = Conversation(id: kitchenConversation, title: "Kitchen plans", messages: [
            Message(id: kitchenMessage, role: .user,
                    text: "We're redoing the kitchen this winter. New cabinets and quartz counters, and the budget is about $18,000.",
                    createdAt: day("2026-11-22 19:31")),
            Message(role: .assistant, text: "That budget usually covers mid-range cabinets and quartz for a kitchen that size. Want a rough breakdown?",
                    createdAt: day("2026-11-22 19:32")),
        ], createdAt: day("2026-11-22 19:31"), updatedAt: day("2026-11-22 19:32"))
        let flight = Conversation(id: flightConversation, title: "Lisbon flights", messages: [
            Message(id: flightMessage, role: .user, text: "Find me flights to Lisbon on March 12. I always want an aisle seat.",
                    createdAt: day("2026-11-28 08:47")),
            Message(role: .assistant, text: "Here are three nonstop options on March 12, each with aisle seats still open.",
                    createdAt: day("2026-11-28 08:48")),
        ], createdAt: day("2026-11-28 08:47"), updatedAt: day("2026-11-28 08:48"))
        for conversation in [kitchen, flight] {
            try? repository.saveConversation(conversation)
            for (ordinal, message) in conversation.messages.enumerated() {
                try? repository.saveMessage(message, conversationID: conversation.id, ordinal: ordinal)
            }
        }
        return [flight, kitchen]
    }

    private static func type(_ text: String, into placeholder: String, in root: NSView, window: NSWindow) {
        func fields(_ view: NSView) -> [NSTextField] {
            ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields)
        }
        guard let field = fields(root).first(where: { $0.placeholderString == placeholder }) else { return }
        window.makeFirstResponder(field)
        if let editor = field.currentEditor() as? NSTextView {
            editor.insertText(text, replacementRange: NSRange(location: 0, length: 0))
        } else {
            field.stringValue = text
            NotificationCenter.default.post(name: NSControl.textDidChangeNotification, object: field)
        }
    }
}

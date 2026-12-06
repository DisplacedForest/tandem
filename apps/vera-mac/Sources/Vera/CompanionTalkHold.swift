import Foundation

struct CompanionHoldGate: Sendable {
    let control: CompanionTalkControl
    let turn: NativeConversationTurn
    let typedHere: Bool
    let known: Set<UUID>
    let said: String
    let earlier: String?
    let authorizer: NativeRequestAuthorizer
    let toolTimeout: Duration
    let ledger: CompanionTalkLedger
}

enum CompanionHoldTools {
    static let setAsideName = "set_work_aside"
    static let pickUpName = "pick_work_up"
    static let changeName = "change_work"
    static let names: Set<String> = [setAsideName, pickUpName, changeName]
    static let workLimit = 4000
    static let changeIndex = 900
    static let promptChecks = 20

    static func about(_ ask: String, _ entry: CompanionTalkEntry, among entries: [CompanionTalkEntry], only: String) -> String {
        ask + CompanionTalkTools.quoted(NativeInstructionCheck.clean(entry.description)) + "."
            + CompanionTalkTools.others(entry, entries) + " Answer authorized only if the message clearly means this one thing and " + only
    }

    static func setAside(_ entry: CompanionTalkEntry?) -> String? {
        guard let entry else { return CompanionHoldCopy.notGoing }
        if entry.canSetAside { return nil }
        switch entry.phase {
        case .setAside: return CompanionHoldCopy.alreadyAside
        case .finished: return CompanionTalkCopy.alreadyFinished
        case .couldNotFinish, .stopped: return CompanionTalkCopy.alreadyEnded
        case .stopping: return CompanionTalkCopy.alreadyStopping
        case .newer: return CompanionHoldCopy.newer
        default: return CompanionHoldCopy.notGoing
        }
    }

    static func pickUpRefusal(_ entry: CompanionTalkEntry?) -> String? {
        guard let entry else { return CompanionHoldCopy.notAside }
        if entry.canPickUp { return nil }
        return entry.phase == .newer ? CompanionHoldCopy.newer : CompanionHoldCopy.notAside
    }

    static func change(_ entry: CompanionTalkEntry?) -> String? {
        guard let entry else { return CompanionHoldCopy.cannotChange }
        if entry.phase == .newer { return CompanionHoldCopy.newer }
        if entry.phase == .stopping { return CompanionTalkCopy.alreadyStopping }
        return entry.canStop ? nil : CompanionHoldCopy.cannotChange
    }

    static func carried(reference: NativeTaskReference, firstAsked: String?, snapshots: [NativeTaskSnapshot],
                        done: [String], unsure: [String]) -> NativeCompanionCarried {
        func bounded(_ text: String, _ limit: Int) -> String {
            String(String.UnicodeScalarView(text.unicodeScalars.prefix(limit)))
        }
        let before = reference.request.dot?.carried
        let typed = reference.request.dot?.typedRequest ?? ""
        let asked = before?.request ?? [firstAsked ?? "", typed, reference.request.objective].first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? ""
        let newest = snapshots.last
        var sources: [NativeTaskSource] = []
        for source in (newest?.checkpoint.sources ?? []) + (before?.sources ?? []) where !sources.contains(where: { $0.n == source.n }) {
            guard source.url.utf8.count <= 8192, sources.count < NativeCompanionCarried.sourceLimit else { continue }
            sources.append(NativeTaskSource(n: source.n, title: bounded(source.title, NativeCompanionCarried.titleLimit),
                                            url: source.url, read: source.read))
        }
        let note = newest?.checkpoint.note.map { bounded(CompanionTalkTools.clipped($0.text, NativeCompanionCarried.noteLimit), NativeCompanionCarried.noteLimit) }
        func kept(_ titles: [String]) -> [String] {
            var seen: [String] = []
            for title in titles.map({ bounded(CompanionTalkTools.clipped($0, NativeCompanionCarried.titleLimit), NativeCompanionCarried.titleLimit) }) where !seen.contains(title) && !title.isEmpty {
                if seen.count < NativeCompanionCarried.effectLimit { seen.append(title) }
            }
            return seen
        }
        return NativeCompanionCarried(request: asked,
                                      note: note.flatMap { $0.isEmpty ? nil : $0 }, sources: sources,
                                      done: kept((before?.done ?? []) + done), unsure: kept((before?.unsure ?? []) + unsure))
    }
}

enum CompanionHoldCopy {
    static let guide = "To put one thing aside until the person asks for it again, call set_work_aside. To carry on with something that is put aside, call pick_work_up. To change what one thing should do, call change_work with the whole job as it now stands. Each works only as the very first thing in your reply, only when the person's current message asks for it, and only for one item. If more than one item could be what they mean, ask which one and call nothing. Putting something aside has no time on it and is not a reminder, so never say you'll come back to it by yourself. Afterwards say in one line what you did, in the first person, for example: I've put the library comparison aside."

    static let setAsideDescription = "Puts one thing you are doing in this conversation aside, so it rests where it got to until the person wants it picked back up. When to use: the person wants one of the things in the list of your work given with this reply paused for now, with no time named. When not to use: to end it for good, use stop_work; to have it carry on at a set time, which this cannot do, say so, because putting aside is not a reminder; when more than one item could be meant, ask which one and call nothing. Effects: holds that one thing; anything already under way finishes, and nothing more happens until it is picked back up. Prerequisites: call it as the very first thing in your reply, with item set to that entry's item code; it works only for a message the person typed in this conversation, and the app checks that the message really asks for this. Returns result and changed; say in one line what you put aside, and never promise to come back to it by yourself. If changed is false, follow the sentence in result."
    static let pickUpDescription = "Carries on with one thing that was put aside. When to use: the person wants an entry whose state is put aside, in the list of your work given with this reply, to continue. When not to use: for something that finished, stopped or could not finish, which cannot be picked up, so offer to start it again as something new; when more than one item could be meant, ask which one and call nothing. Effects: that one thing carries on from where it got to. Prerequisites: call it as the very first thing in your reply, with item set to that entry's item code; it works only for a message the person typed in this conversation, and the app checks that the message really asks for this. Returns result and changed; say in one line what you picked back up. If changed is false, follow the sentence in result."
    static let changeDescription = "Changes what one thing you are doing in this conversation should do. When to use: the person wants different or extra results from one of the things in the list of your work given with this reply, while it is still going or put aside. When not to use: to end it, use stop_work; for something that already ended, offer to start it again as something new; when more than one item could be meant, ask which one and call nothing. Effects: stops the current run of that thing and starts it again on the changed job, carrying over what was already found; anything it already did is not undone, and nothing can change while you are paused. Prerequisites: call it as the very first thing in your reply; item is the entry's item code and work is the whole job as it now stands after the change, written so it makes sense by itself, up to \(CompanionHoldTools.workLimit) characters; it works only for a message the person typed in this conversation, and the app checks that the message really asks for this change. Returns result and changed, and may list already_done and may_have_happened; say in one line what changed and mention those plainly. If changed is false, follow the sentence in result."
    static let setAsideTitle = "Put work aside"
    static let pickUpTitle = "Pick work back up"
    static let changeTitle = "Change work"

    static let invalid = "Nothing was changed. Give one item code from the current list."
    static let invalidChange = "Nothing was changed. Give one item code from the current list and the whole job as it now stands."
    static let notGoing = "Nothing was changed. That one isn't going right now, so there's nothing to put aside. Say so plainly."
    static let alreadyAside = "Nothing was changed. That one is already put aside. Say so plainly."
    static let newer = "Nothing was changed. That one was saved by a newer version of the app, so it can't be touched until the app is updated. Say so plainly."
    static let setAside = "Put aside. It stays where it got to until the person asks you to pick it back up."
    static let settingAside = "Put aside. Anything it had already sent is finishing, and it does nothing more until the person asks you to pick it back up."
    static let couldNotSetAside = "Nothing was changed. It couldn't be put aside just now. Tell the person and suggest trying again."
    static let notAside = "Nothing was changed. That one isn't put aside, so there's nothing to pick back up. Say so plainly."
    static let pickedUp = "Picked back up. It carries on from where it got to."
    static let couldNotPickUp = "Nothing was changed. It couldn't be picked back up just now. Tell the person and suggest trying again."
    static let cannotChange = "Nothing was changed. That one has already ended, so there's nothing to change. If the person wants more, they can ask for it as something new. Say so plainly."
    static let couldNotChange = "Nothing was changed. It couldn't be changed just now. Tell the person and suggest trying again."
    static let resting = "Nothing was changed. You are paused, so nothing new can start. Tell the person to resume you and ask again."
    static let changed = "Changed. What you were doing before has stopped, and you are now doing the job as it stands, with what you had already found."
    static let stoppedOnly = "What you were doing before has stopped, but the changed job couldn't be started. Tell the person plainly and suggest asking for it again."
    static let changedWorkCouldNotStart = "I couldn't start the changed work. Ask me for it again."
    static let changeSaved = "The change is saved. What you were doing before is finishing stopping, and the changed job starts by itself as soon as it has. Tell the person that in one line. They don't need to say it again."
    static let changeWithdrawn = "Stopped. The changed job was waiting to start and now won't. Say so plainly."
    static let changeResting = "The person changed this one. The changed job starts when you are resumed. Stopping this one now also drops the changed job."
    static let changeWaiting = "The person changed this one. It is finishing stopping, and the changed job starts by itself as soon as it has. Stopping this one now also drops the changed job."

    static let modelSentences: [String] = [guide, setAsideDescription, pickUpDescription, changeDescription, setAsideTitle, pickUpTitle, changeTitle,
                                           invalid, invalidChange, notGoing, alreadyAside, newer, setAside, settingAside, couldNotSetAside, notAside,
                                           pickedUp, couldNotPickUp, cannotChange, couldNotChange, resting, changed, stoppedOnly, changeSaved, changeWaiting, changeResting, changeWithdrawn,
                                           NativeCompanionWorker.carriedLead]
}

extension ChatStore {
    func companionHoldCleared(_ gate: CompanionHoldGate, handle: String, eligible: @escaping @Sendable (CompanionTalkEntry?) -> String?,
                              about: @Sendable (CompanionTalkEntry) -> String) async throws -> (entry: CompanionTalkEntry?, refusal: NativeJSONValue?) {
        func no(_ sentence: String) -> (entry: CompanionTalkEntry?, refusal: NativeJSONValue?) { (nil, CompanionTalkTools.refusal(sentence)) }
        guard gate.typedHere else { return no(CompanionTalkCopy.notTyped) }
        guard CompanionTalkTools.firstInReply() else { return no(CompanionTalkCopy.notFirst) }
        guard let entry = gate.control.entry(handle) else { return no(CompanionTalkCopy.unknownItem) }
        guard gate.known.contains(entry.referenceID) else { return no(CompanionTalkCopy.startedAfter) }
        let turn = gate.turn
        let live = await MainActor.run { (self.turnOwned(turn), self.companionTalkLive(entry.referenceID)) }
        guard live.0 else { return no(CompanionTalkCopy.notCurrent) }
        if let sentence = eligible(live.1) { return no(sentence) }
        let question = about(entry)
        guard await CompanionTalkTools.checkable(gate.said, action: question, earlier: gate.earlier, authorizer: gate.authorizer) else { return no(CompanionTalkCopy.tooLong) }
        let cleared = try await gate.authorizer.confirms(said: gate.said, action: question, earlier: gate.earlier)
        try Task.checkCancellation()
        guard cleared else { return no(CompanionTalkCopy.unclear) }
        let after = await MainActor.run { (self.turnOwned(turn), self.companionTalkLive(entry.referenceID)) }
        guard after.0 else { return no(CompanionTalkCopy.notCurrent) }
        if let sentence = eligible(after.1) { return no(sentence) }
        return (entry, nil)
    }

    func companionHoldTools(_ gate: CompanionHoldGate) -> [NativeToolDefinition] {
        let entries = gate.control.entries
        let item: NativeJSONValue = .object(["type": .string("string"), "minLength": .number(1),
                                             "maxLength": .number(Double(CompanionTalkTools.handleLimit)),
                                             "description": .string("The item code of the entry, exactly as given in the list of your work.")])
        let single: NativeJSONValue = .object(["type": .string("object"), "additionalProperties": .bool(false),
                                               "required": .array([.string("item")]), "properties": .object(["item": item])])
        let ledger = gate.ledger
        let kept: @Sendable (String, NativeJSONValue) -> NativeJSONValue = { key, outcome in
            if case .object(let fields) = outcome, fields["changed"] == .bool(true) { ledger.keep(key, outcome) }
            return outcome
        }
        let setAside = NativeToolDefinition(id: CompanionTalkTools.toolID, name: CompanionHoldTools.setAsideName, title: CompanionHoldCopy.setAsideTitle,
            description: CompanionHoldCopy.setAsideDescription, parameters: single,
            confirmation: .none, timeout: gate.toolTimeout, effect: .read, isAvailable: { true },
            execute: { [weak self] arguments in
                guard Set(arguments.keys) == ["item"], let handle = CompanionTalkTools.text(arguments, "item", limit: CompanionTalkTools.handleLimit) else {
                    return CompanionTalkTools.refusal(CompanionHoldCopy.invalid)
                }
                let key = "aside|" + handle
                if let earlierResult = gate.ledger.recall(key) { return earlierResult }
                guard let self else { return CompanionTalkTools.refusal(CompanionTalkCopy.notCurrent) }
                let cleared = try await self.companionHoldCleared(gate, handle: handle, eligible: CompanionHoldTools.setAside) { entry in
                    CompanionHoldTools.about("Put this one thing aside for now: ", entry, among: entries,
                                             only: "asks to pause it, hold it or put it aside, with no time named.")
                }
                guard let entry = cleared.entry else { return cleared.refusal ?? CompanionTalkTools.refusal(CompanionHoldCopy.couldNotSetAside) }
                return kept(key, await self.companionTalkHold(entry.referenceID, resume: false))
            })
        let pickUp = NativeToolDefinition(id: CompanionTalkTools.toolID, name: CompanionHoldTools.pickUpName, title: CompanionHoldCopy.pickUpTitle,
            description: CompanionHoldCopy.pickUpDescription, parameters: single,
            confirmation: .none, timeout: gate.toolTimeout, effect: .read, isAvailable: { true },
            execute: { [weak self] arguments in
                guard Set(arguments.keys) == ["item"], let handle = CompanionTalkTools.text(arguments, "item", limit: CompanionTalkTools.handleLimit) else {
                    return CompanionTalkTools.refusal(CompanionHoldCopy.invalid)
                }
                let key = "pickup|" + handle
                if let earlierResult = gate.ledger.recall(key) { return earlierResult }
                guard let self else { return CompanionTalkTools.refusal(CompanionTalkCopy.notCurrent) }
                let cleared = try await self.companionHoldCleared(gate, handle: handle, eligible: CompanionHoldTools.pickUpRefusal) { entry in
                    CompanionHoldTools.about("Carry on with this one thing that was put aside: ", entry, among: entries,
                                             only: "asks to pick it back up, resume it or carry on with it.")
                }
                guard let entry = cleared.entry else { return cleared.refusal ?? CompanionTalkTools.refusal(CompanionHoldCopy.couldNotPickUp) }
                return kept(key, await self.companionTalkHold(entry.referenceID, resume: true))
            })
        let change = NativeToolDefinition(id: CompanionTalkTools.toolID, name: CompanionHoldTools.changeName, title: CompanionHoldCopy.changeTitle,
            description: CompanionHoldCopy.changeDescription,
            parameters: .object(["type": .string("object"), "additionalProperties": .bool(false),
                                 "required": .array([.string("item"), .string("work")]),
                                 "properties": .object(["item": item,
                                                        "work": .object(["type": .string("string"), "minLength": .number(1),
                                                                         "maxLength": .number(Double(CompanionHoldTools.workLimit)),
                                                                         "description": .string("The whole job as it now stands after the change, written so it makes sense by itself.")])])]),
            confirmation: .none, timeout: gate.toolTimeout, effect: .read, isAvailable: { true },
            execute: { [weak self] arguments in
                guard Set(arguments.keys) == ["item", "work"],
                      let handle = CompanionTalkTools.text(arguments, "item", limit: CompanionTalkTools.handleLimit),
                      let work = CompanionTalkTools.text(arguments, "work", limit: CompanionHoldTools.workLimit) else {
                    return CompanionTalkTools.refusal(CompanionHoldCopy.invalidChange)
                }
                let key = "change|" + handle
                if let earlierResult = gate.ledger.recall(key) { return earlierResult }
                guard let self else { return CompanionTalkTools.refusal(CompanionTalkCopy.notCurrent) }
                guard await MainActor.run(body: { !self.dotProfile.isPaused }) else { return CompanionTalkTools.refusal(CompanionHoldCopy.resting) }
                let cleared = try await self.companionHoldCleared(gate, handle: handle, eligible: CompanionHoldTools.change) { entry in
                    CompanionHoldTools.about("Change what this one thing should do, so that the job becomes "
                                             + CompanionTalkTools.quoted(NativeInstructionCheck.clean(work)) + ". The thing: ",
                                             entry, among: entries, only: "asks for this change to it.")
                }
                guard let entry = cleared.entry else { return cleared.refusal ?? CompanionTalkTools.refusal(CompanionHoldCopy.couldNotChange) }
                return kept(key, await self.companionTalkChange(entry.referenceID, work: work, gate: gate))
            })
        return [setAside, pickUp, change]
    }

    func companionTalkHold(_ id: UUID, resume: Bool) async -> NativeJSONValue {
        let failed = resume ? CompanionHoldCopy.couldNotPickUp : CompanionHoldCopy.couldNotSetAside
        guard let tracker = nativeTaskTracker else { return CompanionTalkTools.refusal(failed) }
        let snapshot = await tracker.hold(id, resume: resume)
        reloadNativeTaskReferences()
        guard let snapshot else { return CompanionTalkTools.refusal(failed) }
        if snapshot.state.isTerminal {
            return CompanionTalkTools.refusal(snapshot.state == .completed ? CompanionTalkCopy.alreadyFinished : CompanionTalkCopy.alreadyEnded)
        }
        if resume {
            guard !snapshot.held, snapshot.state != .unknown else { return CompanionTalkTools.refusal(failed) }
            return .object(["result": .string(CompanionHoldCopy.pickedUp), "changed": .bool(true)])
        }
        guard snapshot.held else { return CompanionTalkTools.refusal(failed) }
        let sentence = snapshot.state == .paused ? CompanionHoldCopy.setAside : CompanionHoldCopy.settingAside
        return .object(["result": .string(sentence), "changed": .bool(true)])
    }

    func setCompanionWorkAside(_ item: CompanionActivityItem, resume: Bool) {
        guard case .task(let id) = item.source, let tracker = nativeTaskTracker else { return }
        Task { [weak self] in
            _ = await tracker.hold(id, resume: resume)
            self?.reloadNativeTaskReferences()
        }
    }

    func companionTalkChange(_ id: UUID, work: String, gate: CompanionHoldGate) async -> NativeJSONValue {
        guard nativeTaskService != nil, let projection = repository as? any NativeTaskProjectionRepository,
              let old = (try? projection.taskReference(id: id)) ?? nil else {
            return CompanionTalkTools.refusal(CompanionHoldCopy.couldNotChange)
        }
        let trial = CompanionHoldTools.carried(reference: old, firstAsked: companionFirstAsked(old), snapshots: CompanionTalkTools.oldestFirst(nil, old.snapshot), done: [], unsure: [])
        let origin = NativeTaskOrigin(conversationID: gate.turn.conversationID, userMessageID: gate.turn.userMessageID,
                                      assistantMessageID: gate.turn.assistantMessageID, index: CompanionHoldTools.changeIndex)
        let refusals = await carriedRefusals(messageID: gate.turn.userMessageID, said: gate.said, authorizer: gate.authorizer)
        let (profile, usable) = askedWorkProfile()
        let engine = nativeTaskEngine.base.flatMap { try? NativeTaskEngineIdentity($0) } ?? NativeTaskLocalEngine.identity
        guard usable, turnOwned(gate.turn),
              ChatStore.fittedChange(work, connectedToolIDs: dotProfile.connectedToolIDs?.sorted(), said: gate.said, carried: trial,
                                    refusals: refusals, profile: profile, engine: engine) != nil else {
            return CompanionTalkTools.refusal(CompanionHoldCopy.couldNotChange)
        }
        let change = NativeTaskPendingChange(work: work, said: gate.said, origin: origin, refusals: refusals)
        let stopped = await companionTalkStop(id)
        guard case .object(let stopFields) = stopped, stopFields["changed"] == .bool(true) else {
            let ended = companionTalkLive(id).map { !$0.phase.ongoing } ?? true
            return CompanionTalkTools.refusal(ended ? CompanionHoldCopy.cannotChange : CompanionHoldCopy.couldNotChange)
        }
        var outcome: [String: NativeJSONValue] = ["changed": .bool(true)]
        var tail = ""
        if let done = stopFields["already_done"] {
            tail += CompanionTalkCopy.alreadyDone
            outcome["already_done"] = done
        }
        if let unsure = stopFields["may_have_happened"] {
            tail += CompanionTalkCopy.maybeDone
            outcome["may_have_happened"] = unsure
        }
        guard (try? projection.saveTaskChange(id: id, change: change)) != nil else {
            reloadNativeTaskReferences()
            outcome["result"] = .string(CompanionHoldCopy.stoppedOnly + tail)
            return .object(outcome)
        }
        for _ in 0..<CompanionHoldTools.promptChecks {
            _ = await nativeTaskTracker?.fresh(id)
            reloadNativeTaskReferences()
            await startSettledChanges()
            if ((try? projection.taskReference(id: id)) ?? nil)?.replacedBy != nil { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        reloadNativeTaskReferences()
        guard let replacement = ((try? projection.taskReference(id: id)) ?? nil)?.replacedBy else {
            let waiting = ((try? projection.taskReference(id: id)) ?? nil)?.pendingChange != nil
            outcome["result"] = .string((waiting ? CompanionHoldCopy.changeSaved : CompanionHoldCopy.stoppedOnly) + tail)
            return .object(outcome)
        }
        let started = (try? projection.taskReference(id: replacement)) ?? nil
        let accepted = started.map { $0.deliveryState != .rejected && !$0.cancelRequested } ?? false
        outcome["result"] = .string((accepted ? CompanionHoldCopy.changed : CompanionHoldCopy.stoppedOnly) + tail)
        return .object(outcome)
    }

    func companionFirstAsked(_ reference: NativeTaskReference) -> String? {
        let loaded = conversations.first { $0.id == reference.origin.conversationID }
        let conversation = loaded ?? (try? repository?.listConversations().first { $0.id == reference.origin.conversationID })
        return conversation?.messages.first { $0.id == reference.origin.userMessageID }?.text
    }

    func startSettledChanges() async {
        guard nativeTaskReferences.contains(where: { $0.pendingChange != nil && $0.replacedBy == nil }),
              let service = nativeTaskService, let projection = repository as? any NativeTaskProjectionRepository,
              let references = try? projection.taskReferences(conversationID: nil) else { return }
        for old in references where old.pendingChange != nil && old.replacedBy == nil && !changesStarting.contains(old.id) {
            guard let change = old.pendingChange else { continue }
            let saved = ((try? projection.taskProjection(id: old.id)) ?? nil)?.snapshot
            let snapshots = CompanionTalkTools.oldestFirst(saved, old.snapshot)
            let stoppedBeforeStart = old.remoteTaskID == nil && old.deliveryState == .rejected
            guard snapshots.contains(where: { $0.state.isTerminal }) || stoppedBeforeStart else { continue }
            var (done, unsure) = CompanionTalkTools.effects(snapshots)
            let notes = snapshots.map(\.checkpoint.effects).max { $0.count < $1.count } ?? []
            let unsaved = companionTalkUnsaved(old, notes: notes)
            for title in unsaved.done where !done.contains(title) { done.append(title) }
            for title in unsaved.unsure where !unsure.contains(title) { unsure.append(title) }
            let carried = CompanionHoldTools.carried(reference: old, firstAsked: companionFirstAsked(old), snapshots: snapshots, done: done, unsure: unsure)
            let (profile, usable) = askedWorkProfile()
            guard usable, !dotProfile.isPaused else { continue }
            let connected = dotProfile.connectedToolIDs?.sorted()
            let engine = nativeTaskEngine.base.flatMap { try? NativeTaskEngineIdentity($0) } ?? NativeTaskLocalEngine.identity
            guard let request = ChatStore.fittedChange(change.work, connectedToolIDs: connected, said: change.said, carried: carried,
                                                       refusals: change.refusals, profile: profile, engine: engine)?.request else {
                _ = try? projection.withdrawTaskChange(id: old.id)
                companionError = CompanionHoldCopy.changedWorkCouldNotStart
                reloadNativeTaskReferences()
                continue
            }
            let resolver = nativeRuleSource.resolver(for: change.origin.conversationID, requestText: "")
            let earlier = old.request.brief
            guard let linked = try? NativeTaskTools.briefed(request, NativeTaskBrief(
                outcome: request.objective, words: nil, exclusions: nil,
                origin: .init(conversationID: change.origin.conversationID, messageID: change.origin.userMessageID.uuidString, mode: "manual", scheduleID: nil),
                rules: NativeRulePrompt.applicable(resolver.records, context: resolver.context, now: resolver.now).map(\.id),
                checks: earlier?.checks ?? [], format: earlier?.format ?? "report", prior: old.id.uuidString)) else {
                _ = try? projection.withdrawTaskChange(id: old.id)
                companionError = CompanionHoldCopy.changedWorkCouldNotStart
                reloadNativeTaskReferences()
                continue
            }
            changesStarting.insert(old.id)
            _ = try? await service.submitChange(id: old.id, change: change, request: linked, profile: profile)
            changesStarting.remove(old.id)
            reloadNativeTaskReferences()
        }
    }
}

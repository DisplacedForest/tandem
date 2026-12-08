import Foundation

enum NativeTaskProjection {
    static let carryOnChoices: Set<String> = ["continue", "finish"]
    static let workingLine = "Working on it."

    static func carriesOn(_ snapshot: NativeTaskSnapshot) -> Bool {
        guard snapshot.state == .needsDecision, let choices = snapshot.decision?.choices else { return false }
        return choices.count == carryOnChoices.count && Set(choices) == carryOnChoices
    }

    static func display(reference: NativeTaskReference, snapshot: NativeTaskSnapshot?,
                        connectionNote: String? = nil, retryPending: Bool = false)
        throws -> (card: NativeTaskCardPresentation, artifact: NativeResearchArtifact?) {
        var shown = try projected(reference: reference, snapshot: snapshot, connectionNote: connectionNote, retryPending: retryPending)
        guard reference.request.scheduleID != nil else { return shown }
        shown.card.milestone = SavedWording.scheduled(shown.card.milestone)
        shown.card.connectionNote = shown.card.connectionNote.map(SavedWording.scheduled)
        return shown
    }

    private static func projected(reference: NativeTaskReference, snapshot: NativeTaskSnapshot?,
                                  connectionNote: String?, retryPending: Bool)
        throws -> (card: NativeTaskCardPresentation, artifact: NativeResearchArtifact?) {
        let id = reference.id.uuidString
        let dot = reference.createRequest.workerType == "companion"
        let document = reference.createRequest.workerType == "document" || dot
        let scheduled = reference.request.scheduleID != nil
        let neutral = dot || scheduled
        let work = neutral ? "Work" : document ? "Writing" : "Research"
        var card = NativeTaskCardPresentation(
            id: id, title: NativeTaskDelivery.workTitle(reference, snapshot: snapshot), status: .preparing,
            milestone: "The request is saved here.", connectionNote: connectionNote.map(SavedWording.current),
            canCancel: true, workerType: reference.createRequest.workerType)
        if scheduled { card.scheduled = true }
        guard let snapshot else {
            if reference.deliveryState == .rejected {
                card.status = .failed
                card.milestone = reference.lastDeliveryError.map(SavedWording.current).flatMap { actionableReasons.contains($0) ? $0 : nil }
                    ?? "\(work) couldn't start."
                card.canCancel = false
            } else if reference.cancelRequested {
                card.status = .stopping
                let blocked = reference.lastDeliveryError.map(SavedWording.current).map(actionableReasons.contains) ?? false
                card.milestone = blocked ? NativeTaskCardPresentation.stoppingBlockedLine : "Waiting to confirm that \(work.lowercased()) has stopped."
                card.canCancel = false
            } else if let reason = reference.lastDeliveryError ?? connectionNote {
                card.notStarted = true
                card.milestone = notStartedLine(reason)
                card.connectionNote = nil
            }
            return (card, nil)
        }
        guard snapshot.id == reference.remoteTaskID, snapshot.workerType == reference.createRequest.workerType else {
            throw NativeTaskHTTPError.invalidResponse
        }
        let sources = document ? [] : try displaySources(snapshot.checkpoint.sources)
        card.sources = sources
        card.canCancel = !snapshot.state.isTerminal && !reference.cancelRequested && !snapshot.cancelRequested
        if snapshot.state == .unknown {
            card.status = .newer
            card.milestone = NativeTaskCardPresentation.newerLine
            card.canCancel = false
            return (card, nil)
        }
        let count = sources.count
        let sourcePhrase = "\(count) \(count == 1 ? "source" : "sources")"
        let saved = document ? documentProgress(snapshot.checkpoint) : nil
        if (reference.cancelRequested || snapshot.cancelRequested) && !snapshot.state.isTerminal {
            card.status = .stopping
            if document {
                card.milestone = saved.map { "Stopping. \($0)" } ?? "Stopping the current step."
            } else {
                card.milestone = count > 0 ? "\(neutral ? "Stopping the work" : "Stopping research"). Saved \(sourcePhrase)." : "Stopping the current step."
            }
            return (card, nil)
        }
        if snapshot.held {
            card.status = .setAside
            card.milestone = NativeTaskCardPresentation.setAsideLine
            card.canPickUp = true
            return (card, nil)
        }
        card.canSetAside = !snapshot.state.isTerminal
        switch snapshot.state {
        case .paused, .unknown: break
        case .queued, .running:
            card.status = snapshot.state == .running ? .working : .queued
            if dot {
                card.milestone = workingLine
            } else if document {
                card.milestone = documentMilestone(snapshot.checkpoint, scheduled: scheduled)
            } else {
                switch snapshot.checkpoint.phase.flatMap(NativeResearchPhase.init(rawValue:)) {
                case .gather:
                    card.milestone = count > 0 ? "Gathered \(sourcePhrase). Checking the remaining questions." : "Looking for useful sources."
                case .rag: card.milestone = "Checking saved knowledge alongside the gathered sources."
                case .synthesize:
                    card.milestone = count > 0 ? "Preparing the report from \(sourcePhrase)." : "Checking whether enough evidence is available."
                case .plan, .condense, nil: card.milestone = neutral ? "Planning the work." : "Planning the research."
                }
            }
        case .blocked:
            card.status = .queued
            if snapshot.checkpoint.nativeUnavailable != nil {
                card.milestone = reference.profile?.requiresCredential == true
                    ? "Keep Tandem open with the original model profile and its saved credential. \(work) will continue when it is available."
                    : "Keep Tandem open with the original model profile. \(work) will continue when it is available."
            } else {
                card.milestone = "Waiting for \(work.lowercased()) to become available again."
            }
        case .needsDecision:
            guard let decision = snapshot.decision, !decision.id.isEmpty,
                  decision.prompt.unicodeScalars.count <= decisionPromptScalars else {
                throw NativeTaskHTTPError.invalidResponse
            }
            if dot, carriesOn(snapshot) {
                card.status = .working
                card.milestone = workingLine
                break
            }
            card.status = .needsInput
            card.milestone = retryPending ? "Your retry is saved. Waiting to continue."
                : SavedWording.question(decision.prompt)
            card.canRetry = decision.choices.contains("retry") && !retryPending
            if dot, !retryPending, let details = decision.details, details.unicodeScalars.count <= 20000 { card.details = details }
            if dot, !retryPending { card.covers = CardAnswers.shown(decision.covers) }
            if dot, !retryPending { card.neverTitle = CardAnswers.shown(decision.never) }
            if dot, !retryPending { card.service = decision.service }
            if dot, !retryPending { card.arguments = decision.arguments }
            if dot, !retryPending { card.notice = CardAnswers.shown(decision.notice) }
        case .failed:
            card.status = .failed
            let again = neutral ? "Start the work again" : document ? "Start a new document" : "Start a new research request"
            switch snapshot.checkpoint.failureReason {
            case let reason? where dot && NativeDSHWorker.failureMessages[reason] != nil:
                card.milestone = NativeDSHWorker.failureMessages[reason] ?? NativeDSHWorker.stoppedMessage
            case NativeDSHWorker.notFinishedReason where dot: card.milestone = NativeDSHWorker.notFinishedLine(snapshot.checkpoint.effects)
            case "input_limit" where dot: card.milestone = "The assignment and its notes are too large. Start the work again with less."
            case "input_limit" where scheduled: card.milestone = "What the schedule asks for is too large. Edit the schedule to ask for less."
            case "input_limit": card.milestone = document ? "The brief, inputs or outline are too large. Start a new document with a shorter brief." : "The research input is too large. Start a smaller research request."
            case "request_conflict": card.milestone = "The saved request could not be resumed safely. \(again)."
            case "profile_changed" where document: card.milestone = NativeTaskWorkerFailures.modelChangedMessage
            case "progress_too_large": card.milestone = NativeDocumentWorker.progressTooLargeMessage
            case "plan_too_large":
                let sizes = snapshot.checkpoint.oversize ?? []
                card.milestone = sizes.count == 2
                    ? NativeResourcePolicy.planTooLarge(needed: sizes[0], room: sizes[1])
                    : "This document would need more than Tandem can save in one document. Ask for it as two documents."
            case "result_too_large":
                let sizes = snapshot.checkpoint.oversize ?? []
                card.milestone = sizes.count == 2
                    ? NativeResourcePolicy.tooLarge(sizes[0], limit: sizes[1], document: document)
                    : "The finished result is larger than Tandem can save. The finished parts are kept."
            default:
                if dot {
                    card.milestone = "I couldn't finish this."
                } else if document {
                    let lead = neutral ? "The work couldn't finish." : unfinishedWriting
                    card.milestone = saved.map { "\(lead) \($0)" } ?? lead
                } else {
                    let lead = neutral ? "The work couldn't finish." : "Research couldn't finish."
                    card.milestone = count > 0 ? "\(lead) The gathered sources are saved." : lead
                }
            }
            if dot, snapshot.checkpoint.failureReason == NativeDSHWorker.notFinishedReason,
               let done = unfinishedReport(snapshot.result, objective: reference.request.objective, shown: card.milestone) {
                card.answer = done.answer
                card.sources = done.sources
            }
        case .canceled:
            card.status = .stopped
            if dot {
                let unsure = snapshot.checkpoint.unconfirmedEffects
                card.milestone = unsure.isEmpty ? "Stopped." : "Stopped. Check whether this finished: " + unsure.joined(separator: "; ") + "."
            } else if document {
                card.milestone = saved.map { "Stopped. \($0)" } ?? (scheduled ? "Stopped before anything was saved." : "Stopped before any sections were written.")
            } else {
                card.milestone = count > 0 ? "Stopped with \(sourcePhrase) saved." : "Stopped before any sources were saved."
            }
        case .completed where dot:
            guard let result = snapshot.result, result.query == reference.request.objective,
                  result.kind == "companion_report",
                  result.report.utf8.count <= NativeTaskStore.maximumResultBytes,
                  (result.summary ?? "").unicodeScalars.count <= 2000,
                  (result.title ?? "").unicodeScalars.count <= 200,
                  [nil, NativeCompanionShape.answer, NativeCompanionShape.document].contains(result.shape) else {
                throw NativeTaskHTTPError.invalidResponse
            }
            let companionSources = try displaySources(result.sources, numbered: NativeWebTools.maximumSources)
            card.status = .completed
            card.sources = companionSources
            card.why = result.why
            if NativeTaskOutcome.shown(snapshot) == .partial { card.leftUndone = true }
            if NativeTaskOutcome.shown(snapshot) == .replied { card.usedNoTool = true }
            if let stop = result.stop, stop.drawable {
                card.stop = stop
                card.milestone = ""
                return (card, nil)
            }
            if result.shape == NativeCompanionShape.answer {
                let answer = result.report.trimmingCharacters(in: .whitespacesAndNewlines)
                card.milestone = answer.isEmpty && !card.partlyDone ? "Finished." : ""
                card.answer = answer.isEmpty ? nil : answer
                return (card, nil)
            }
            guard !result.report.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                card.milestone = card.partlyDone ? "" : "Finished."
                return (card, nil)
            }
            if result.why != nil {
                let left = CitationResolver.scan(result.summary ?? "", known: Set(companionSources.map(\.n))).text
                card.milestone = String(left.trimmingCharacters(in: .whitespacesAndNewlines).prefix(280))
            } else {
                card.milestone = scheduled && !card.partlyDone ? "It's ready to open." : ""
            }
            return (card, NativeResearchArtifact(
                id: snapshot.id, title: NativeTaskDelivery.workTitle(reference, snapshot: snapshot),
                report: result.report, sources: companionSources, kind: "document", scheduled: scheduled ? true : nil))
        case .completed:
            guard let result = snapshot.result, result.query == reference.request.objective,
                  !result.report.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw NativeTaskHTTPError.invalidResponse
            }
            if document {
                guard result.kind == "document_report", result.sources.isEmpty,
                      result.report.utf8.count <= NativeTaskStore.maximumResultBytes else {
                    throw NativeTaskHTTPError.invalidResponse
                }
                card.status = .completed
                card.milestone = !snapshot.checkpoint.unrevised.isEmpty ? NativeTaskProjection.unrevisedLine(snapshot.checkpoint.unrevised.count)
                    : scheduled ? "It's ready to open." : ""
                return (card, NativeResearchArtifact(
                    id: snapshot.id, title: NativeTaskDelivery.workTitle(reference, snapshot: snapshot),
                    report: result.report, sources: [], kind: "document", scheduled: scheduled ? true : nil))
            }
            guard result.kind == "research_report", result.report.unicodeScalars.count <= NativeResourcePolicy.savedResultBytes else {
                throw NativeTaskHTTPError.invalidResponse
            }
            let resultSources = try displaySources(result.sources)
            try validateCitations(result.report, sources: resultSources)
            card.status = .completed
            card.milestone = scheduled ? "It's ready to open." : "The report is ready."
            card.sources = resultSources
            return (card, NativeResearchArtifact(
                id: snapshot.id, title: reference.request.objective,
                report: result.report, sources: resultSources, scheduled: scheduled ? true : nil))
        }
        return (card, nil)
    }

    static let actionableReasons: Set<String> = [NativeTaskError.invalidEngine.localizedDescription,
                                                  NativeTaskError.engineChanged.localizedDescription]

    static let reconnectingNotes: Set<String> = [NativeTaskHTTPError.unavailable.localizedDescription,
                                                  NativeTaskHTTPError.status(503).localizedDescription,
                                                  NativeTaskHTTPError.invalidResponse.localizedDescription,
                                                  refreshFailedNote, waitingToReconnectNote]
    static let refreshFailedNote = "Research progress couldn't be refreshed."
    static let waitingToReconnectNote = "The request is saved and waiting to reconnect."

    static func notStartedLine(_ saved: String) -> String {
        let shown = SavedWording.current(saved)
        return actionableReasons.contains(shown) ? shown : NativeTaskCardPresentation.keepsTryingLine
    }

    static func unfinishedReport(_ result: NativeResearchTaskResult?, objective: String, shown: String) -> (answer: String, sources: [PulseSource])? {
        guard let result, result.query == objective, result.kind == "companion_report",
              result.report.utf8.count <= NativeTaskStore.maximumResultBytes,
              (result.summary ?? "").unicodeScalars.count <= 2000,
              (result.title ?? "").unicodeScalars.count <= 200,
              [nil, NativeCompanionShape.answer, NativeCompanionShape.document].contains(result.shape),
              let sources = try? displaySources(result.sources, numbered: NativeWebTools.maximumSources) else { return nil }
        let line = shown.trimmingCharacters(in: .whitespacesAndNewlines)
        let answer = result.report.components(separatedBy: "\n\n")
            .filter { $0.trimmingCharacters(in: .whitespacesAndNewlines) != line }
            .joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return answer.isEmpty ? nil : (answer, sources)
    }

    static func answerDocument(_ card: NativeTaskCardPresentation) -> NativeResearchArtifact? {
        guard card.isCompanion, card.status == .completed,
              let answer = card.answer?.trimmingCharacters(in: .whitespacesAndNewlines), !answer.isEmpty else { return nil }
        return NativeResearchArtifact(id: card.id, title: card.title, report: answer, sources: card.sources, kind: "document", scheduled: card.scheduled)
    }

    static let unfinishedWriting = "Writing couldn't finish."

    static func documentProgress(_ checkpoint: NativeTaskCheckpoint) -> String? {
        let planned = checkpoint.outline.count
        guard planned > 0 else { return nil }
        let written = WorkDocument.writtenSections(checkpoint)
        let sectionWord = written == 1 ? "section" : "sections"
        return written > 0 ? "Saved \(written) \(sectionWord) of \(planned)." : "The outline is saved."
    }

    static let decisionPromptScalars = 2000

    static let condensingLine = "Condensing the material so it fits."

    static func unrevisedLine(_ count: Int) -> String {
        count == 1 ? "One section wasn't revised." : "\(count) sections weren't revised."
    }

    static func documentMilestone(_ checkpoint: NativeTaskCheckpoint, scheduled: Bool = false) -> String {
        let planned = checkpoint.outline.count
        let phase = checkpoint.phase.flatMap(NativeDocumentPhase.init(rawValue:))
        if let phase, [.draft, .revise].contains(phase),
           checkpoint.shrinkStep == "\(phase.rawValue):\(checkpoint.drafts.count):\(checkpoint.revisions.count)" {
            let splitting: Bool = phase == .draft && checkpoint.splitting == true
            if splitting { return NativeTaskWorkerFailures.splittingNote }
            if checkpoint.reaskReason != nil { return NativeTaskWorkerFailures.askingAgainNote }
        }
        switch phase {
        case .condense: return condensingLine
        case .draft:
            guard planned > 0 else { return "Planning the outline." }
            return "Drafting section \(min(checkpoint.drafts.count + 1, planned)) of \(planned)."
        case .revise:
            guard planned > 0 else { return "Planning the outline." }
            if let section = checkpoint.rewrite?.first, section < planned { return "Writing section \(section + 1) of \(planned) again." }
            return "Revising section \(min(checkpoint.revisions.count + 1, planned)) of \(planned)."
        case .assemble: return scheduled ? "Putting it together." : "Putting the document together."
        case .outline, nil: return "Planning the outline."
        }
    }

    static func displaySources(_ sources: [NativeTaskSource], numbered cap: Int? = nil) throws -> [PulseSource] {
        let highest = cap ?? max(1, sources.count)
        guard sources.count <= highest, Set(sources.map(\.n)).count == sources.count else {
            throw NativeTaskHTTPError.invalidResponse
        }
        return try sources.map { source in
            guard (1...highest).contains(source.n), source.title.unicodeScalars.count <= NativeTaskSource.labelScalars,
                  source.url.unicodeScalars.count <= 1024 else {
                throw NativeTaskHTTPError.invalidResponse
            }
            let title = source.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return PulseSource(n: source.n, title: title.isEmpty ? "Saved reference" : title,
                               url: NativeResearchReportSafety.destination(source.url)?.absoluteString ?? "local")
        }
    }

    private static func validateCitations(_ report: String, sources: [PulseSource]) throws {
        let expression = try NSRegularExpression(pattern: "\\[([0-9]+)\\]")
        let text = report as NSString
        let matches = expression.matches(in: report, range: NSRange(location: 0, length: text.length))
        let indices = Set(sources.map { String($0.n) })
        guard !matches.isEmpty, matches.allSatisfy({ match in
            let number = text.substring(with: match.range(at: 1)).drop(while: { $0 == "0" })
            return indices.contains(number.isEmpty ? "0" : String(number))
        }) else { throw NativeTaskHTTPError.invalidResponse }
    }
}

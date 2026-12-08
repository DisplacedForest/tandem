import Foundation

struct NativeMessageEnvelope: Codable, Hashable, Sendable {
    var spokenText: String
    var displayBlocks: [NativeDisplayBlock]

    private enum CodingKeys: String, CodingKey {
        case spokenText = "spoken_text"
        case displayBlocks = "display_blocks"
    }

    var speechInput: String { NativeSpokenText.clean(spokenText) }

    mutating func reconcile(card: NativeTaskCardPresentation, artifact: NativeResearchArtifact?) {
        if let index = displayBlocks.firstIndex(where: { $0.id == "task:" + card.id }) {
            displayBlocks[index] = .taskCard(card)
        } else {
            displayBlocks.append(.taskCard(card))
        }
        if let artifact {
            if let index = displayBlocks.firstIndex(where: { $0.id == "artifact:" + artifact.id }) {
                displayBlocks[index] = .artifact(artifact)
            } else {
                displayBlocks.append(.artifact(artifact))
            }
        }
    }
}

enum NativeSpokenText {
    static func clean(_ text: String) -> String {
        var result = text.replacingOccurrences(
            of: "\\[([^\\]]+)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            let matches = detector.matches(in: result, range: NSRange(result.startIndex..., in: result))
            for match in matches.reversed() {
                if let range = Range(match.range, in: result) { result.removeSubrange(range) }
            }
        }
        result = result.replacingOccurrences(
            of: "(?i)\\b(?:[a-z][a-z0-9+.-]*://|www\\.)[^\\s<>]+", with: "", options: .regularExpression)
        return result.strippedMarkdown()
            .replacingOccurrences(of: "[ \\t]{2,}", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum NativeDisplayBlock: Codable, Hashable, Identifiable, Sendable {
    case taskCard(NativeTaskCardPresentation)
    case link(NativeDisplayLink)
    case artifact(NativeResearchArtifact)
    case fileChange(NativeFileChange)
    case commandRun(NativeCommandRun)
    case ruleOffer(NativeRuleOffer)
    case serviceGrant(NativeServiceGrant)

    var id: String {
        switch self {
        case .taskCard(let card): return "task:" + card.id
        case .link(let link): return "link:" + link.id
        case .artifact(let artifact): return "artifact:" + artifact.id
        case .fileChange(let change): return "file:" + change.id
        case .commandRun(let run): return "command:" + run.id
        case .ruleOffer(let offer): return offer.blockID
        case .serviceGrant(let grant): return grant.blockID
        }
    }

    private enum CodingKeys: String, CodingKey {
        case type, link, artifact
        case taskCard = "task_card"
        case fileChange = "file_change"
        case commandRun = "command_run"
        case ruleOffer = "rule_offer"
        case serviceGrant = "service_grant"
    }
    private enum Kind: String, Codable {
        case taskCard = "task_card", link, artifact, fileChange = "file_change", commandRun = "command_run", ruleOffer = "rule_offer"
        case serviceGrant = "service_grant"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .type) {
        case .taskCard: self = .taskCard(try container.decode(NativeTaskCardPresentation.self, forKey: .taskCard))
        case .link: self = .link(try container.decode(NativeDisplayLink.self, forKey: .link))
        case .artifact: self = .artifact(try container.decode(NativeResearchArtifact.self, forKey: .artifact))
        case .fileChange: self = .fileChange(try container.decode(NativeFileChange.self, forKey: .fileChange))
        case .commandRun: self = .commandRun(try container.decode(NativeCommandRun.self, forKey: .commandRun))
        case .ruleOffer: self = .ruleOffer(try container.decode(NativeRuleOffer.self, forKey: .ruleOffer))
        case .serviceGrant: self = .serviceGrant(try container.decode(NativeServiceGrant.self, forKey: .serviceGrant))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .taskCard(let card):
            try container.encode(Kind.taskCard, forKey: .type)
            try container.encode(card, forKey: .taskCard)
        case .link(let link):
            try container.encode(Kind.link, forKey: .type)
            try container.encode(link, forKey: .link)
        case .artifact(let artifact):
            try container.encode(Kind.artifact, forKey: .type)
            try container.encode(artifact, forKey: .artifact)
        case .fileChange(let change):
            try container.encode(Kind.fileChange, forKey: .type)
            try container.encode(change, forKey: .fileChange)
        case .commandRun(let run):
            try container.encode(Kind.commandRun, forKey: .type)
            try container.encode(run, forKey: .commandRun)
        case .ruleOffer(let offer):
            try container.encode(Kind.ruleOffer, forKey: .type)
            try container.encode(offer, forKey: .ruleOffer)
        case .serviceGrant(let grant):
            try container.encode(Kind.serviceGrant, forKey: .type)
            try container.encode(grant, forKey: .serviceGrant)
        }
    }
}

struct NativeDisplayLink: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var title: String
    var url: String

    var destination: URL? {
        guard let value = URL(string: url),
              ["https", "http"].contains(value.scheme?.lowercased() ?? ""),
              value.host?.isEmpty == false, value.user == nil, value.password == nil else { return nil }
        return value
    }
}

struct NativeResearchArtifact: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var title: String
    var report: String
    var sources: [PulseSource]
    var taskOutput: NativeTaskOutputReference? = nil
    var kind: String? = nil
    var scheduled: Bool? = nil

    var isDocument: Bool { kind == "document" }
    var openTitle: String { scheduled == true ? "Open" : isDocument ? "Open document" : "Open report" }
}

struct NativeTaskOutputReference: Codable, Hashable, Sendable {
    var taskID: String
    var index: Int
}

struct NativeTaskCardPresentation: Codable, Hashable, Identifiable, Sendable {
    enum Status: String, Codable, Sendable {
        case preparing, queued, working, stopping, stopped, completed, needsInput, failed, setAside, newer

        var title: String { title(document: false) }

        func title(document: Bool) -> String {
            switch self {
            case .preparing: return document ? "Starting the document" : "Starting research"
            case .queued: return "Ready to continue"
            case .working: return document ? "Writing" : "Researching"
            case .stopping: return document ? "Stopping writing" : "Stopping research"
            case .stopped: return document ? "Writing stopped" : "Research stopped"
            case .completed: return document ? "Document ready" : "Research complete"
            case .needsInput: return "Needs your answer"
            case .failed: return "Couldn't finish"
            case .setAside: return "Put aside"
            case .newer: return "Needs an update"
            }
        }

        var icon: InterfaceIcon { icon(document: false) }

        func icon(document: Bool) -> InterfaceIcon {
            switch self {
            case .preparing, .queued: return .scheduled
            case .working: return document ? .edit : .research
            case .stopping, .stopped: return .stopped
            case .completed: return .done
            case .needsInput: return .question
            case .failed: return .failed
            case .setAside: return .paused
            case .newer: return .update
            }
        }
    }

    enum Completion: Equatable, Sendable {
        case stopped, needsYou, partly, done

        var title: String {
            switch self {
            case .stopped: return NativeTaskCardPresentation.workStopped
            case .needsYou: return RefusalCopy.needsYou
            case .partly: return NativeTaskCardPresentation.partlyDoneTitle
            case .done: return "Work done"
            }
        }

        var icon: InterfaceIcon {
            switch self {
            case .stopped, .partly: return .stopped
            case .needsYou: return .needsYou
            case .done: return .done
            }
        }

        var glyph: OngoingWorkItem.Glyph {
            switch self {
            case .stopped, .partly: return .partly
            case .needsYou: return .needsYou
            case .done: return .done
            }
        }

        var symbol: String {
            switch self {
            case .stopped, .partly: return "stop.circle"
            case .needsYou: return "questionmark.circle"
            case .done: return "checkmark.circle"
            }
        }
    }

    var id: String
    var title: String
    var status: Status
    var milestone: String
    var sources: [PulseSource] = []
    var connectionNote: String? = nil
    var canCancel: Bool = false
    var canRetry: Bool = false
    var workerType: String? = nil
    var choices: [String]? = nil
    var details: String? = nil
    var covers: String? = nil
    var neverTitle: String? = nil
    var service: NativeServiceTool? = nil
    var notice: String? = nil
    var arguments: String? = nil
    var answer: String? = nil
    var why: NativeRuleWhy? = nil
    var stop: NativeTaskStop? = nil
    var canSetAside: Bool? = nil
    var canPickUp: Bool? = nil
    var scheduled: Bool? = nil
    var notStarted: Bool? = nil
    var leftUndone: Bool? = nil

    static let workStopped = "Work stopped"
    static let partlyDoneTitle = "Partly done"
    static let waitingTitle = "Waiting to reconnect"
    static let waitingLine = "Saved here. It carries on when Tandem reconnects."
    static let notStartedTitle = "Hasn't started yet"
    static let keepsTryingLine = "The request is saved here. Tandem keeps trying to start it."
    static let stoppingBlockedLine = "Tandem can't confirm this until work can run here again. Check Runs in Settings, Services."
    static let setAsideLine = "Put aside."
    static let newerLine = "A newer version of the app saved this. Update to carry on with it."
    static let setAsideTitle = "Put aside"
    static let pickUpTitle = "Pick back up"

    var isDocument: Bool { workerType == "document" }
    var isCompanion: Bool { workerType == "companion" }
    var readsAsWork: Bool { isCompanion || scheduled == true }
    var stoppedStep: NativeTaskStop? { isCompanion && status == .completed ? stop.flatMap { $0.drawable ? $0 : nil } : nil }
    var stoppedHere: Bool { stoppedStep.map { $0.reason != NativeTaskStop.left } ?? false }
    var needsYou: Bool { isCompanion && status == .completed && !stoppedHere && (why != nil || stoppedStep != nil) }

    var completion: Completion? {
        guard isCompanion && status == .completed else { return nil }
        return stoppedHere ? .stopped : needsYou ? .needsYou : leftUndone == true ? .partly : .done
    }

    var partlyDone: Bool { completion == .partly }

    var listGlyph: OngoingWorkItem.Glyph {
        completion?.glyph ?? OngoingWork.presentation(status: status, document: isDocument, hasArtifact: false).glyph
    }

    func listState(_ otherwise: String) -> String { completion != nil && completion != .done ? statusTitle : otherwise }
    var statusTitle: String {
        if notStarted == true { return Self.notStartedTitle }
        if asksRetry { return Status.failed.title }
        return readsAsWork ? workTitle : status.title(document: isDocument)
    }
    var asksRetry: Bool { status == .needsInput && offeredChoices == ["retry"] }
    var offeredChoices: [String] {
        guard let choices else { return canRetry ? ["retry"] : [] }
        return choices.filter { Self.choiceTitle($0) != nil }
    }

    static func choiceTitle(_ choice: String) -> String? {
        switch choice {
        case "retry": return "Retry"
        case "it_happened": return "It happened"
        case "it_did_not": return "It didn't happen"
        case "stop": return "Stop here"
        default: return NativeCardChoices.wireTitle(choice)
        }
    }

    private var workTitle: String {
        switch status {
        case .preparing: return "Starting the work"
        case .working: return "Working on it"
        case .stopping: return "Stopping the work"
        case .stopped: return Self.workStopped
        case .completed: return completion?.title ?? "Work done"
        case .needsInput: return "Needs your answer"
        case .queued, .failed, .setAside, .newer: return status.title(document: false)
        }
    }
    var statusIcon: InterfaceIcon {
        notStarted == true ? .scheduled : completion?.icon ?? status.icon(document: isDocument)
    }
    var stopTitle: String { notStarted == true ? "Stop" : readsAsWork ? "Stop work" : isDocument ? "Stop writing" : "Stop research" }
}

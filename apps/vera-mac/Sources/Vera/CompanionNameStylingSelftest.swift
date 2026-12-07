import Foundation

extension SelfTest {
    @MainActor
    static func runCompanionNameStyling() throws {
        let require = NativeTaskFixture.require
        let placeholder = CompanionSentence.placeholder
        let dot = try NativeSchedule(owner: .dot, workerType: "research", title: "Morning check", instruction: "Check",
                                     cadence: .daily(minuteOfDay: 420), timeZone: TimeZone(identifier: "UTC")!)
        let pausedNote = NativeScheduleControls.pausedNote(dot, assistantPaused: true) ?? ""
        let cases: [(String, String, String)] = [
            (pausedNote, "Paused with Ada", "Paused with your companion"),
            (NativeScheduleControls.title(.resumeAssistant), "Resume Ada", "Resume your companion"),
            (ArtifactLibrarySelection.companionFilterTitle, "From Ada", "From your companion"),
            ("Ask anything. It goes to {name}'s thread.", "Ask anything. It goes to Ada's thread.", "Ask anything. It goes to your companion's thread."),
            (CompanionErrorCopy.loadLead, "Scheduled work for Ada is paused because its saved state couldn't be read.",
             "Scheduled work for your companion is paused because its saved state couldn't be read."),
            (CompanionErrorCopy.pauseLead, "Ada couldn't be paused. Try again.", "Your companion couldn't be paused. Try again."),
            (CompanionErrorCopy.resumeLead, "Ada couldn't be resumed. Try again.", "Your companion couldn't be resumed. Try again."),
            (CompanionErrorCopy.saveLead, "Ada couldn't save that. Try again.", "Your companion couldn't save that. Try again."),
            (CompanionErrorCopy.threadLead, "Ada's conversation couldn't be opened. Try again.", "Your companion's conversation couldn't be opened. Try again."),
            (CompanionErrorCopy.resetLead, "Ada couldn't fully start over. Try again.", "Your companion couldn't fully start over. Try again."),
        ]
        for (template, named, unnamed) in cases {
            try require(template.contains(placeholder), "The template names the companion: \(template)")
            try require(CompanionSentence.plain(template, name: "Ada") == named, "Named rendering: \(template)")
            try require(CompanionSentence.plain(template, name: nil) == unnamed, "Unnamed rendering: \(template)")
            try require(CompanionSentence.plain(template, name: "  ") == unnamed, "A blank name reads as unnamed: \(template)")
            for name in ["Ada", nil] as [String?] {
                try require(!CompanionSentence.plain(template, name: name).contains(placeholder), "No placeholder survives: \(template)")
            }
        }
        try require(CompanionSentence.plain("Message {name}…", name: nil) == "Message your companion…", "Mid-sentence unnamed stays lowercase")
        try require(CompanionSentence.plain("Work {name} runs on a schedule while Tandem is open or in the menu bar.", name: nil)
                    == "Work your companion runs on a schedule while Tandem is open or in the menu bar.", "The schedule header reads unnamed")
        try require(CompanionSentence.plain("{name} follows these everywhere. You can also just say one in chat.", name: nil)
                    == "Your companion follows these everywhere. You can also just say one in chat.", "The preferences line starts a sentence")
        try require(CompanionSentence.plain("{name} isn't connected. Set up the connection", name: "Ada") == "Ada isn't connected. Set up the connection",
                    "The connection call to action names the companion")

        let toCompanion = NativeScheduleControls.resultsLine("Daily at 7:00 AM. ", toCompanion: true)
        try require(toCompanion.plain(name: "Ada") == "Daily at 7:00 AM. Results go to Ada", "Results go to the named companion")
        try require(toCompanion.plain(name: nil) == "Daily at 7:00 AM. Results go to your companion", "Results go to the unnamed companion")
        let detail = NativeScheduleControls.resultsLine("Research. Daily at 7:00 AM. ", toCompanion: true, end: ".")
        try require(detail.plain(name: "Ada") == "Research. Daily at 7:00 AM. Results go to Ada.", "The detail line ends with a period")
        let ownChat = NativeScheduleControls.resultsLine("Daily at 7:00 AM. ", toCompanion: false)
        try require(ownChat == .literal("Daily at 7:00 AM. Results go to its own chat"), "A chat's own schedule names no companion")
        try require(CompanionLine.literal("Keep {name}").plain(name: "Ada") == "Keep {name}", "Literal text is never filled in")
        try require(CompanionSentence.plain(NativeScheduleControls.title(.runNow), name: "Ada") == "Run now", "Other controls stay as they were")

        struct Full: LocalizedError { var errorDescription: String? { "disk full" } }
        for name in ["Ada", nil] as [String?] {
            let store = ChatStore(nativeConfig: nil, nativeTransport: nil, repository: nil)
            store.adoptAssistantName(name)
            let subject = name ?? "Your companion"
            store.reportCompanionConfigurationError(CompanionErrorCopy.saveLead, cause: Full())
            let saved = CompanionLine.named(CompanionErrorCopy.saveLead)
            try require(store.chatConfigurationError == "\(subject) couldn't save that. Try again.", "The plain error is finished text with no reason")
            try require(store.chatConfigurationErrorLine == saved, "Real text draws the styled line")
            try require(store.companionOpeningErrorLine == saved, "The opening view draws the styled line")
            try require(store.focusedChatConfigurationError == nil, "An ordinary chat is not shown the companion's error")
            store.companionAttachments = []
            store.companionDraft = "hello"
            _ = store.sendCompanion()
            try require(store.companionError == store.chatConfigurationError && store.companionErrorLine == saved,
                        "A failed quick panel send shows the same styled line")
            store.adoptAssistantName("Moss")
            try require(store.chatConfigurationError == "Moss couldn't save that. Try again." && store.chatConfigurationErrorLine == saved,
                        "A rename carries into the error and keeps it styled")
            try require(store.companionError == "Moss couldn't save that. Try again." && store.companionErrorLine == saved,
                        "A rename carries into the quick panel's copy")
            store.adoptAssistantName(nil)
            try require(store.chatConfigurationError == "Your companion couldn't save that. Try again." && store.chatConfigurationErrorLine == saved,
                        "Removing the name carries into the error")
            store.adoptAssistantName(name)
            store.chatConfigurationError = "Messages couldn't load: offline"
            try require(store.companionConfigurationError == nil, "An unrelated error replaces the companion's")
            try require(store.chatConfigurationErrorLine == .literal("Messages couldn't load: offline"), "An unrelated error draws as plain text")
            try require(store.focusedChatConfigurationError == "Messages couldn't load: offline", "An ordinary chat still shows an ordinary error")
            try require(store.companionErrorLine == saved, "The quick panel keeps its own styled line after the shared error is replaced")
            store.adoptAssistantName("Moss")
            try require(store.chatConfigurationError == "Messages couldn't load: offline", "A rename leaves an unrelated error alone")
            try require(store.companionError == "Moss couldn't save that. Try again." && store.companionErrorLine == saved,
                        "A rename still reaches the quick panel's line after the shared error is replaced")
            store.companionError = "Folders can be added from the main window."
            try require(store.companionPanelError == nil && store.companionErrorLine == .literal("Folders can be added from the main window."),
                        "Another quick panel error replaces the styled one")
            store.companionError = nil
            store.adoptAssistantName(name)
            store.reportCompanionConfigurationError(CompanionErrorCopy.saveLead, cause: Full())
            store.companionDraft = "hello"
            _ = store.sendCompanion()
            store.saveDotProfile { _ in }
            try require(store.chatConfigurationError == nil && store.companionConfigurationError == nil && store.companionError == nil,
                        "A save that works clears the earlier save error everywhere it showed")
            store.reportCompanionConfigurationError(CompanionErrorCopy.threadLead, cause: Full())
            store.saveDotProfile { _ in }
            try require(store.chatConfigurationErrorLine == .named(CompanionErrorCopy.threadLead),
                        "A save that works leaves a different companion error alone")
            store.chatConfigurationError = "Messages couldn't load: offline"
            store.saveDotProfile { _ in }
            try require(store.chatConfigurationError == "Messages couldn't load: offline", "A save that works leaves an unrelated error alone")
            store.reportCompanionConfigurationError(CompanionErrorCopy.threadLead, cause: Full())
            store.chatConfigurationError = nil
            try require(store.companionConfigurationError == nil && store.chatConfigurationErrorLine == nil, "Clearing the error clears the styled line")
            struct Odd: LocalizedError { var errorDescription: String? { "bad {name} value" } }
            store.reportCompanionConfigurationError(CompanionErrorCopy.loadLead, cause: Odd())
            try require(store.chatConfigurationError == "Scheduled work for \(name ?? "your companion") is paused because its saved state couldn't be read.",
                        "A reason holding the placeholder never reaches the line")
            store.chatConfigurationError = nil
        }
        try require(IntegrationsText.scopes(["focused", "assistant"]).plain(name: "Ada") == "Focused chats, Ada", "The scope list names the companion")
        try require(IntegrationsText.scopes(["focused", "assistant"]).plain(name: nil) == "Focused chats, your companion", "The scope list reads plainly unnamed")
        try require(IntegrationsText.scopes(["assistant"]).plain(name: nil) == "Your companion", "A lone companion scope starts with a capital")
        try require(IntegrationsText.scopes(["focused", IntegrationsText.ownWorkScope]).plain(name: "Ada") == "Focused chats, Work Ada does on its own", "Work done alone names the companion")
        try require(IntegrationsText.scopes([IntegrationsText.ownWorkScope]).plain(name: nil) == "Work your companion does on its own", "Work done alone reads plainly unnamed")
        try require(IntegrationsText.scopes(["focused"]) == .literal("Focused chats"), "A list without the companion is finished text")
        try require(IntegrationsText.scopeOrder(CompanionSubject(nil)).last?.title == "Work your companion does on its own"
                    && IntegrationsText.scopeOrder(CompanionSubject("Ada")).last?.title == "Work Ada does on its own", "The checkbox reads the same")
    }
}

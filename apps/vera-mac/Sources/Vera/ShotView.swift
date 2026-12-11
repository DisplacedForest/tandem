import SwiftUI

/// Render-safe mirror of the app for headless screenshots (ImageRenderer can't render
/// ScrollView contents or TextField). Renders the icon rail + the chosen surface.
struct ShotView: View {
    let store: ChatStore
    var section: AppSection = .chat
    var emptyChat: Bool = false
    var needsConnection: Bool = false
    var attachDemo: Bool = false
    var streaming: Bool = false
    var folder: Bool = false
    var folderState: FolderAvailability = .usable
    var command: Bool = false
    var schedule: Bool = false
    var summaryOpen: Bool = false
    var chrome: ShotChrome = .window
    var collapsedSidebar: Bool = false
    var fullScreenShot: Bool = false
    var mentions: Bool = false
    var jumpToLatest: Bool = false
    var dotHeader: Bool = false
    var companionPanel: CompanionOverviewModel? = nil
    var companionSelection: String? = nil
    var companionProfileOpen = false
    var companionNewSince = Date.distantFuture
    var height: CGFloat = 760
    var artifactSelection: String? = nil
    var artifactFilter: ArtifactKindFilter = .all
    var artifactSearch = ""
    var artifactNotice: ArtifactExportNotice? = nil
    var projectSelection: String? = nil
    var integrationsSeed: IntegrationsShotFixture.Seeded? = nil
    var workColumn = false
    var workCollapsed = false
    var voiceAvailability = ComposerVoiceAvailability(dictation: false, voiceChat: false)
    var dictating = false
    var cardChat: CardShotChat? = nil
    var transcript: [Message]? = nil
    var width: CGFloat = 1180

    enum ShotChrome: Equatable { case window }

    var body: some View {
        Group {
            switch chrome {
            case .window: windowBody
            }
        }
        .frame(width: width, height: height)
        .foregroundStyle(Theme.textPrimary)
    }

    private var documentWidth: CGFloat? {
        WorkDocumentMetrics.paneWidth(available: width - (collapsedSidebar ? VeraSidebar.collapsedWidth : VeraSidebar.expandedWidth) - 1)
    }

    private var windowBody: some View {
        HStack(spacing: 0) {
            shellChrome
            Group {
                switch section {
                case .memory: memory
                case .scheduled:
                    if let chat = store.shownScheduleChat {
                        VStack(spacing: 0) {
                            ConversationTopBar(conversation: chat)
                            conversationColumn
                        }
                    } else {
                        ScheduledMain()
                    }
                case .artifacts:
                    ArtifactsView(initialSelection: artifactSelection, initialFilter: artifactFilter,
                                  initialSearch: artifactSearch, initialExportNotice: artifactNotice)
                case .projects: ProjectsView(initialSelection: projectSelection)
                case .integrations:
                    IntegrationsView(initialTab: integrationsSeed?.tab ?? .personal,
                                     initialSearch: integrationsSeed?.search ?? "")
                case .vera, .chat:
                    if let document = store.shownWorkDocument, documentWidth == nil {
                        WorkDocumentPane(document: document, fills: true, onClose: {})
                    } else if emptyChat, companionPanel == nil, section != .vera {
                        VStack(spacing: 0) { ConversationTopBar(); emptyChatShot }
                    } else {
                        HStack(alignment: .top, spacing: 0) {
                            if let companionPanel {
                                CompanionProfileLayout(state: .constant(shotProfileState), fixed: companionPanel,
                                                       selectedID: companionSelection) { conversationColumn }
                            } else {
                                VStack(spacing: 0) {
                                    if section == .vera, store.openWorkDocument != nil {
                                        ConversationTopBar(profile: .constant(shotProfileState))
                                    } else {
                                        ConversationTopBar(conversation: emptyChat ? nil : store.selected)
                                    }
                                    conversationColumn
                                }
                            }
                            if workColumn {
                                OngoingWorkPanel(conversationID: store.selectedID, onSelect: { _ in })
                                    .frame(width: OngoingWorkMetrics.panelWidth)
                            }
                            if let document = store.shownWorkDocument, let paneWidth = documentWidth {
                                Divider()
                                WorkDocumentPane(document: document, onClose: {}).frame(width: paneWidth)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.bg)
            .modifier(WindowStripPane(conversation: section == .vera || section == .chat || section == .scheduled))
            .environment(\.conversationSidebar, ConversationSidebarControl(collapsed: collapsedSidebar, fullScreen: fullScreenShot) {})
        }
        .modifier(WindowStripChrome(sidebarWide: !collapsedSidebar, collapsed: collapsedSidebar, fullScreen: fullScreenShot, standIns: true,
                                    canGoBack: true, canGoForward: false, back: {}, forward: {}) {})
    }

    private var conversationColumn: some View {
        VStack(spacing: 0) {
            if emptyChat && section == .vera {
                CompanionOpeningView(error: needsConnection ? .literal(ChatStore.companionNeedsConnection) : store.chatConfigurationErrorLine,
                                     needsConnection: needsConnection, retry: {})
                shotComposerRow(text: shotComposerText, typed: false, active: false, stop: false)
                    .modifier(ShotComposerPill())
                    .padding(.horizontal, 28).padding(.bottom, 18)
            } else if emptyChat { emptyChatShot } else { chat }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
    }

    // Demo messages for the chat screenshot — includes a Vera structured-question card.
    var shotMessages: [Message] {
        if let cardChat { return cardChat.messages }
        if let transcript { return transcript.filter { TranscriptVisibility.shows($0, in: store.selected) } }
        if dotHeader || companionPanel != nil || store.openWorkDocument != nil { return store.selected?.messages ?? [] }
        if schedule { return scheduleMessages }
        if command { return commandMessages }
        if folder { return folderMessages }
        var m = store.selected?.messages ?? []
        m.append(Message(role: .assistant, text: """
        <details type="tool_calls" done="true" name="notes_search"><summary>Tool Executed</summary>"3 notes: packing list, train times, hotel address"</details>
        Three notes mention the **trip**:

        - Packing list
        - Train times
        - Hotel address

        The train times note has the `09:40` departure. Want me to pull them into one note?
        """))
        m.append(Message(role: .user, text: "What moves lumber prices the most?"))
        m.append(Message(role: .assistant, text: """
        Three things do most of the work: housing starts, mill curtailments and the futures curve. Want a short read on each?
        """))
        m.append(Message(role: .assistant, text: "Happy to line up the next batch. Which direction?", ask: VeraAsk.mock()))
        m.append(Message(role: .assistant, text: "Sketched the label mark. Open it in the Canvas to tweak.", artifacts: [Artifact.mock()]))
        m.append(Message.assistant(from: "The downtown farmers market kicks off its 2026 season today.\n\n**Sources** https://www.springfield-downtown.example/news_detail.php https://www.heraldpress.example/story/news/local/2026/06/03/events/90354139007/ https://www.localtv.example/news/downtown-market-2026-schedule.html\n\nLet me know if you want the full vendor list."))
        // A deep-research style cited reply — exercises chips, Sources-section stripping, and the row.
        m.append(Message.assistant(
            from: "Cover crops measurably improve vineyard soil health [1]. Clover mixes also fix nitrogen between rows [2].\n\n**Sources**\n1. Vineyard soil study\n2. Cover crop guide",
            sources: [PulseSource(n: 1, title: "Vineyard soil study", url: "https://viticulture.example/soil-health"),
                      PulseSource(n: 2, title: "Cover crop guide", url: "https://extension.example/cover-crops")]))
        m.append(Message(id: Self.shotPreferenceMessageID, role: .user, text: "Keep answers short with me."))
        m.append(Message(role: .assistant, text: "Will do."))
        return m
    }

    private static let shotPreferenceMessageID = UUID()

    private func shotMarker(for message: Message) -> TranscriptMarker? {
        message.id == Self.shotPreferenceMessageID ? .preferenceSaved("Keep answers short") : nil
    }

    private var commandMessages: [Message] {
        let ran = NativeToolActivity(id: "c1", toolID: NativeCommandTools.toolID, name: NativeCommandTools.runName, title: "Run a command", round: 1,
                                     request: "{\"command\":\"make check\"}", result: "{\"exit_code\":0}", state: .succeeded, confirmationRequired: true)
        return [
            Message(role: .user, text: "Run the checks so we know the plan still parses."),
            Message(role: .assistant, text: "The checks pass. Two files were linted and nothing needs fixing.",
                    toolActivities: [ran],
                    displayBlocks: [
                        .commandRun(NativeCommandRun(id: "shot:c1", command: "make check", directory: "/Volumes/Notes/Greenhouse", outcome: .ran, reason: .userApproved,
                                                     exitCode: 0, stdout: "markdownlint plan.md watering-log.md\n2 files, 0 errors\n", durationMilliseconds: 1840)),
                    ]),
            Message(role: .user, text: "Now rebuild the PDF."),
            Message(role: .assistant, text: "",
                    toolActivities: [NativeToolActivity(id: "c2", toolID: NativeCommandTools.toolID, name: NativeCommandTools.runName, title: "Run a command", round: 1,
                                                        request: "{\"command\":\"make pdf\",\"directory\":\"/Volumes/Notes/Greenhouse\"}", result: nil, state: .pending, confirmationRequired: true)]),
        ]
    }

    private var scheduleActivity: NativeToolActivity {
        NativeToolActivity(id: "s1", toolID: NativeScheduleTools.toolID, name: NativeScheduleTools.toolName, title: "Schedule work", round: 1,
                           request: "{\"title\":\"Morning policy check\",\"instruction\":\"Summarize overnight developments in semiconductor export policy with sources.\",\"results_to\":\"own_chat\",\"repeat\":\"weekdays\",\"time\":\"07:00\"}",
                           result: nil, state: .pending, confirmationRequired: true)
    }

    private var scheduleMessages: [Message] {
        [
            Message(role: .user, text: "Every weekday at 7 research overnight developments in semiconductor export policy and give me a short summary with sources."),
            Message(role: .assistant, text: "", toolActivities: [scheduleActivity]),
        ]
    }

    private var scheduleConfirmation: NativeToolConfirmationRequest {
        NativeToolConfirmationRequest(activity: scheduleActivity)
    }

    private var shotConfirmation: NativeToolConfirmationRequest {
        var request = NativeToolConfirmationRequest(activity: NativeToolActivity(id: "c2", toolID: NativeCommandTools.toolID, name: NativeCommandTools.runName, title: "Run a command", round: 1,
                                                                                 request: "{\"command\":\"make pdf\",\"directory\":\"/Volumes/Notes/Greenhouse\"}", result: nil, state: .pending, confirmationRequired: true))
        let subject = NativeCardSubject(action: .commands, toolID: NativeCommandTools.toolID, toolTitle: "Run a command", command: "make pdf")
        request.subject = subject
        request.choices = NativeCardChoices.offered(subject, place: .chat(conversationID: store.selectedID ?? "shot"))
        request.covers = NativeCardChoices.covers(subject)
        return request
    }

    private var folderMessages: [Message] {
        let before = "# Greenhouse plan\n\nWater every morning.\nCheck the vents at noon.\nLog the temperature.\n"
        let after = "# Greenhouse plan\n\nWater every morning.\nCheck the vents at noon and 4 PM.\nLog the temperature and humidity.\n"
        var activity = NativeToolActivity(id: "e1", toolID: NativeFolderTools.toolID, name: NativeFolderTools.editName, title: "Edit a file", round: 1,
                                          request: "{\"path\":\"~/Greenhouse/plan.md\"}", result: "{\"replacements\":1}", state: .succeeded, confirmationRequired: false)
        activity.result = "{\"path\":\"~/Greenhouse/plan.md\",\"replacements\":1}"
        return [
            Message(role: .user, text: "Add the afternoon vent check and humidity logging to the plan, and start a watering log file."),
            Message(role: .assistant, text: "Updated the plan and started a log you can fill in each morning.",
                    toolActivities: [activity],
                    displayBlocks: [
                        .fileChange(NativeFileChange(id: "shot-edit", path: "/Volumes/Notes/Greenhouse/plan.md", kind: .edited, before: before, after: after)),
                        .fileChange(NativeFileChange(id: "shot-new", path: "/Volumes/Notes/Greenhouse/watering-log.md", kind: .created, before: nil,
                                                     after: "# Watering log\n\n| Date | Minutes | Notes |\n|---|---|---|\n")),
                    ]),
            Message(role: .user, text: "Run the checks so we know the plan still parses."),
            Message(role: .assistant, text: "The checks pass. Two files were linted and nothing needs fixing.",
                    toolActivities: [NativeToolActivity(id: "c1", toolID: NativeCommandTools.toolID, name: NativeCommandTools.runName, title: "Run a command", round: 1,
                                                        request: "{\"command\":\"make check\"}", result: "{\"exit_code\":0}", state: .succeeded, confirmationRequired: true)],
                    displayBlocks: [
                        .commandRun(NativeCommandRun(id: "shot:c1", command: "make check", directory: "/Volumes/Notes/Greenhouse", outcome: .ran, reason: .userApproved,
                                                     exitCode: 0, stdout: "markdownlint plan.md watering-log.md\n2 files, 0 errors\n", durationMilliseconds: 1840)),
                    ]),
        ]
    }

    private var shotGrants: [FolderGrant] { [FolderGrant(id: "shot-grant", path: "/Volumes/Notes/Greenhouse", name: "Greenhouse", bookmark: nil)] }

    private var emptyChatShot: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(spacing: 22) {
                HStack(spacing: 14) {
                    ConversationFigureView(figure: ConversationPresence.greetingFigure(companionThread: store.isVeraThread(store.selectedID)), size: 56)
                    Text("Good afternoon, Jordan").font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(Theme.warmTextPrimary)
                }
                VStack(alignment: .leading, spacing: 8) {
                    if attachDemo {
                        HStack(spacing: 10) {
                            RoundedRectangle(cornerRadius: 12)
                                .fill(LinearGradient(colors: [Theme.accent, Theme.accentGlow],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                                .frame(width: 76, height: 76)
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline, lineWidth: 1))
                            shotFileCard(title: "Vendor Platform Proposal (Software and…", badge: "PPTX")
                            shotSkeletonCard
                        }
                    }
                    shotComposerRow(text: attachDemo ? "What do you make of these?" : "Message \(store.conversationAssistantName)",
                                    typed: attachDemo, active: attachDemo, stop: false)
                }
                .modifier(ShotComposerPill())
                HStack(spacing: 8) {
                    ForEach(["What's on today?", "What's the weather?", "Research a topic for me"], id: \.self) { s in
                        StarterChipLabel(title: s)
                    }
                }
            }
            .frame(maxWidth: 640).padding(.horizontal, 28)
            Spacer(); Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.conversationBackground)
    }

    private func shotComposerRow(text: String, typed: Bool, active: Bool, stop: Bool) -> some View {
        HStack(alignment: .bottom, spacing: 8) {
            ComposerControlGlyph(kind: .plus)
            Text(text).font(.system(size: ConversationMetrics.bodySize))
                .foregroundStyle(typed ? Theme.warmTextPrimary : Theme.warmTextSecondary)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: ComposerControlGlyph.sendSize, alignment: .leading)
            if voiceAvailability.any {
                ComposerVoiceControls(availability: voiceAvailability, dictating: dictating,
                                      assistantName: store.conversationAssistantName, animated: false)
            }
            if stop {
                ComposerControlGlyph(kind: .stop(enabled: true))
            } else {
                ComposerControlGlyph(kind: .send(active: active, generating: false))
            }
        }
    }

    private var shotComposerText: String {
        if mentions { return "@" }
        if dictating { return "Move the dentist appointment to Thursday and remind me the day before" }
        return "Message \(store.conversationAssistantName)"
    }

    private func shotFileCard(title: String, badge: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.textPrimary)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Text(badge).font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 6).padding(.vertical, 2).background(Theme.surfaceHover).clipShape(RoundedRectangle(cornerRadius: 4))
        }
        .padding(10).frame(width: 152, height: 76, alignment: .topLeading)
        .background(Theme.bg).clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline, lineWidth: 1))
    }

    private var shotSkeletonCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            RoundedRectangle(cornerRadius: 6).fill(Theme.surfaceHover).frame(height: 11)
            RoundedRectangle(cornerRadius: 6).fill(Theme.surfaceHover).frame(width: 92, height: 11)
            Spacer(minLength: 0)
            RoundedRectangle(cornerRadius: 6).fill(Theme.surfaceHover).frame(width: 42, height: 14)
        }
        .padding(10).frame(width: 152, height: 76, alignment: .topLeading)
        .background(Theme.bg).clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline, lineWidth: 1))
    }

    private var shellChrome: some View {
        HStack(spacing: 0) {
            VeraSidebar(collapsed: .constant(collapsedSidebar), search: .constant(""), onSelect: { _ in })
                .environmentObject(store)
                .environment(\.renderSafe, true)
            Rectangle().fill(Theme.hairline).frame(width: 1).padding(.top, WindowStripMetrics.height)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var shotProfileState: CompanionProfileState {
        var state = CompanionProfileState(launchedAt: companionNewSince)
        if companionProfileOpen { state.toggle(now: companionNewSince) }
        return state
    }

    private var chat: some View {
        VStack(spacing: 0) {
            if !shotMessages.isEmpty, !store.isVeraThread(store.selectedID), let error = store.focusedChatConfigurationError {
                ChatNotice(text: error).padding(.top, ConversationTopBarMetrics.clearance)
            }
            VStack(alignment: .leading, spacing: 22) {
                ForEach(shotMessages) { message in
                    MessageRow(message: message, pendingConfirmation: cardChat.flatMap { card in message.toolActivities.contains { $0.id == card.confirmation.id } ? card.confirmation : nil }
                        ?? (schedule && message.toolActivities.contains { $0.id == "s1" } ? scheduleConfirmation
                        : command && message.toolActivities.contains { $0.id == "c2" } ? shotConfirmation : nil),
                        onToolDecision: command || cardChat != nil ? { _, _ in } : nil, companionThread: store.isVeraThread(store.selectedID))
                    if let marker = shotMarker(for: message) {
                        TranscriptMarkerRow(marker: marker)
                    }
                    if let selected = store.selected, message.id == store.summaryAnchor(in: selected, visible: shotMessages),
                       let checkpoint = store.chatCheckpoint(selected.id) {
                        ChatSummaryMarkerRow(checkpoint: checkpoint, open: summaryOpen)
                    }
                }
            }
            .padding(.horizontal, 28).padding(.top, ConversationTopBarMetrics.transcriptTop).padding(.bottom, 26)
            .frame(maxWidth: ConversationMetrics.columnWidth, alignment: .leading)
            .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .bottom)
            .clipped()
            .overlay(alignment: .bottom) {
                if jumpToLatest { JumpToLatestButton(action: {}).padding(.bottom, 8) }
            }
            if section == .vera {
                CompanionWorkingLine(work: store.companionBackgroundWork.conversationLine)
                    .padding(.horizontal, 38).padding(.top, 6)
                    .frame(maxWidth: ConversationMetrics.columnWidth)
            }
            VStack(alignment: .leading, spacing: 8) {
                if folder || command || cardChat != nil {
                    FolderGrantChips(grants: cardChat?.grants ?? shotGrants, projectGrants: cardChat?.projectGrants ?? [],
                                     projectName: cardChat?.projectName, onRemove: { _ in }, availability: { _ in folderState })
                }
                if mentions {
                    ComposerMentionList(sections: shotMentionCatalog.sections(""), selection: 1, onHover: { _ in }, onPick: { _ in })
                    Rectangle().fill(Theme.hairline).frame(height: 1)
                }
                shotComposerRow(text: shotComposerText, typed: mentions || dictating, active: dictating, stop: streaming)
            }
            .modifier(ShotComposerPill())
            .padding(.horizontal, 28).padding(.bottom, 18).padding(.top, 6)
            .frame(maxWidth: ConversationMetrics.columnWidth)
        }
        .background(Theme.conversationBackground)

    }

    private var shotMentionCatalog: ComposerMentionCatalog {
        ComposerMentionCatalog(items: [ComposerMentionCatalog.filesItem, ComposerMentionCatalog.folderItem]
            + ComposerMentionCatalog.builtIns(webAvailable: true, imageAvailable: true)
            + [ComposerMentionCatalog.plugin(name: "Home Assistant", serverID: "ha", connected: true, toolIDs: ["a", "b", "c"], allowedIDs: ["a", "b", "c"]),
               ComposerMentionCatalog.plugin(name: "Calendar", serverID: "cal", connected: false, toolIDs: [], allowedIDs: [])])
    }

    private var memory: some View {
        let rows = store.memoryRecords.isEmpty ? NativeMemoryRecord.shotLibrary : store.memoryRecords
        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Memory").font(.system(size: 24, weight: .bold))
                    Text("A local, reviewable library of what Tandem may remember about you.")
                        .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Text("\(rows.count) approved").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
            }
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ready").font(.system(size: 12, weight: .semibold))
                    Text("Tandem only uses memories you approved.")
                        .font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                SettingsSectionLink("Memory settings", tab: .memory)
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
            ForEach(NativeMemoryGroup.allCases) { group in
                let items = rows.filter { $0.group == group }
                VStack(alignment: .leading, spacing: 6) {
                    Text(group.rawValue).font(.system(size: 13, weight: .semibold))
                    ForEach(items) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).font(.system(size: 12, weight: .semibold))
                                Text(item.summary).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                            }
                            Spacer()
                            Text(item.updatedAt.formatted(date: .abbreviated, time: .omitted))
                                .font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                            Image(systemName: "ellipsis")
                        }
                        .padding(10).background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
            Spacer()
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
    }

}

private struct ShotComposerPill: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 8).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: ConversationMetrics.composerRadius, style: .continuous).fill(Theme.cardFill))
            .overlay(RoundedRectangle(cornerRadius: ConversationMetrics.composerRadius, style: .continuous)
                .stroke(Theme.cardStroke, lineWidth: 1))
    }
}

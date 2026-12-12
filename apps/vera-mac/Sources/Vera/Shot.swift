import SwiftUI
import AppKit

/// Headless screenshot helper — renders a surface to a PNG with no window, no screen-capture
/// permission needed. Used for design review (shots dropped into iCloud).
@MainActor
enum Shot {
    static func render(view: String, to path: String, appearance: String = "dark") {
        if SavedRunShot.views.contains(view) {
            SavedRunShot.render(view: view, to: path, appearance: appearance)
        }
        if CompanionProfileOpeningShot.views.contains(view) {
            CompanionProfileOpeningShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if TypingDotsShot.views.contains(view) {
            TypingDotsShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if CompanionNoSettingsShot.views.contains(view) {
            CompanionNoSettingsShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if SpokenAskShot.views.contains(view) {
            SpokenAskShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if DocumentAskShot.views.contains(view) {
            DocumentAskShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if SourcesOnceShot.views.contains(view) {
            SourcesOnceShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if ReplyWorkShot.views.contains(view) {
            ReplyWorkShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if SidebarSearchShot.views.contains(view) {
            SidebarSearchShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if CompanionSummaryShot.views.contains(view) {
            CompanionSummaryShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if ChatContextShot.views.contains(view) {
            ChatContextShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if view == "companion-attention" {
            CompanionAttentionShot.render(to: path)
            return
        }
        if MessageActionsShot.views.contains(view) {
            MessageActionsShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if NewReplyShot.views.contains(view) {
            NewReplyShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if view.hasPrefix("message-layout-") {
            ConversationShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if NativeToolAccessShot.views[view] != nil {
            NativeToolAccessShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if view.hasPrefix(RealMemoryShot.prefix) {
            RealMemoryShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if LegacyScreensShot.views.contains(view) {
            LegacyScreensShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if view.hasPrefix(SettingsTabShot.prefix) {
            SettingsTabShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if view == ResultHighlightShot.view {
            ResultHighlightShot.render(to: path, appearance: appearance)
            return
        }
        if view == MarkdownRepairShot.view {
            MarkdownRepairShot.render(to: path, appearance: appearance)
            return
        }
        if view == "rules" || view.hasPrefix("rules-") {
            RulesShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if view.hasPrefix("composer-") {
            ComposerShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if view.hasPrefix("session-") {
            NativeSessionShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if view.hasPrefix("refusal-") {
            RefusalShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if view.hasPrefix("words-") {
            WordsShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if view.hasPrefix("icons-") {
            IconShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if view.hasPrefix("card-") {
            CardShot.render(view: view, to: path, appearance: appearance)
            return
        }
        if view == "companion-schedule-card" {
            CardShot.render(view: "card-schedule-anything-ada", to: path, appearance: appearance)
            return
        }
        if view == "companion-schedule-card-own-chat" {
            CardShot.render(view: "card-schedule-anything-own-ada", to: path, appearance: appearance)
            return
        }
        if view.hasPrefix("task-card") || ["work-list-unfinished", "work-list-no-tool", "work-partly-done"].contains(view) {
            NativeTaskCardShot.render(view: view, to: path, appearance: appearance)
            return
        }
        // Both color systems must agree headlessly: NSApp.appearance resolves the dynamic
        // NSColor brand tokens, the SwiftUI environment resolves the semantic colors.
        let scheme: ColorScheme = appearance == "light" ? .light : .dark
        NSApplication.shared.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        let artifactSeed = view.hasPrefix("artifacts") ? ArtifactShotFixture.store(variant: view) : nil
        let projectSeed = view.hasPrefix("projects") ? ProjectShotFixture.store(variant: view) : nil
        let integrationsSeed = view.hasPrefix("integrations") ? IntegrationsShotFixture.store(variant: view.replacingOccurrences(of: "integrations-detail", with: "integrations")) : nil
        let workSeed = view == "conversation-work" || view == "conversation-narrow" ? OngoingWorkFixture.store()
            : WorkDocumentShot.views.contains(view) ? WorkDocumentShot.store(finished: view == "document-beside-chat-finished", companion: view == "document-beside-companion",
                                                                               stopped: view == "document-beside-chat-stopped",
                                                                               failed: view == "document-beside-chat-failed") : nil
        unsetenv("VERA_ASSISTANT_NAME")
        if CompanionNameShot.views.contains(view) {
            CompanionNameShot.render(to: path, appearance: appearance)
            return
        }
        if NameStylingShot.views.contains(view) {
            NameStylingShot.render(to: path, view: view, appearance: appearance)
            return
        }
        if PromptIdentityShot.views.contains(view) {
            PromptIdentityShot.render(to: path, view: view, appearance: appearance)
            return
        }
        let store = artifactSeed?.store ?? projectSeed?.store ?? integrationsSeed?.store ?? workSeed ?? ChatStore()
        CompanionNameShot.apply(to: store)
        let size: CGSize
        if view == "integrations-wide" {
            size = CGSize(width: 1900, height: 760)
        } else if view.hasPrefix("integrations") && view.hasSuffix("narrow") {
            size = CGSize(width: 920, height: 760)
        } else if view.hasPrefix("integrations-manage") {
            size = CGSize(width: 1180, height: 1320)
        } else if view.hasPrefix("settings-advanced") {
            size = CGSize(width: 1180, height: 1500)
        } else if view == "image-placeholder" {
            size = CGSize(width: 1800, height: 640)
        } else if view == "brand-gallery" || view.hasPrefix("chats-image-save") {
            size = CGSize(width: 900, height: 640)
        } else if view == "scheduled-editor" {
            size = CGSize(width: 740, height: 560)
        } else if view == "brand-marks" {
            size = CGSize(width: 900, height: 320)
        } else if view == "companion-picker" {
            size = CGSize(width: 640, height: 560)
        } else if view == "companion-states-small" {
            size = CGSize(width: 520, height: 300)
        } else if view == "companion-states" {
            size = CGSize(width: 900, height: 760)
        } else if view == "result-failed-detail" || view == "result-failed-overview" || view == "companion-activity-detail" || ["companion-saved-detail", "companion-aside-detail", "companion-going-detail", "companion-changed-detail", "companion-newer-detail"].contains(view) {
            size = CGSize(width: CompanionProfileMetrics.width + 40, height: 700)
        } else if view == "result-two-at-once" {
            size = CGSize(width: 1180, height: 1380)
        } else if view == "top-bar-menu" {
            size = CGSize(width: 1100, height: 420)
        } else if view == "top-bar-menu-chat" || view == "top-bar-menu-project" {
            size = CGSize(width: 420, height: 440)
        } else if view == "companion-thread" || view == "companion-thread-collapsed" || CompanionShotFixture.workingViews.contains(view) || NativeTaskDeliveryShot.views.contains(view) {
            size = CGSize(width: 1180, height: 1040)
        } else if view.hasPrefix("companion-profile-"), view.hasSuffix("-narrow") {
            size = CGSize(width: 920, height: 900)
        } else if view.hasPrefix("companion-profile-") {
            size = CGSize(width: 1180, height: 900)
        } else if view == "companion" || CompanionShotFixture.waitingViews.contains(view) {
            size = CompanionPanelController.size
        } else if view.hasPrefix("artifacts"), view.hasSuffix("-narrow") {
            size = CGSize(width: 900, height: 760)
        } else if view == "conversation-narrow" {
            size = CGSize(width: 1000, height: 760)
        } else if view == "document-beside-chat-narrow" {
            size = CGSize(width: 920, height: 760)
        } else if WorkDocumentShot.views.contains(view) {
            size = CGSize(width: 1400, height: 860)
        } else {
            size = CGSize(width: 1180, height: 760)
        }

        let content: AnyView
        if view == "projects-preview", let project = store.projects.first {
            content = AnyView(ProjectPreview(project: project, onEdit: {})
                .environmentObject(store).environment(\.renderSafe, true))
        } else if view == "projects-editor", let project = store.projects.first {
            content = AnyView(ProjectEditor(project: project)
                .environmentObject(store).environment(\.renderSafe, true))
        } else if view == "voice" {
            content = AnyView(
                VoiceView(phase: .listening)
                    .environment(\.renderSafe, true)
                    .environmentObject(store)
                    .frame(width: size.width, height: size.height)
                    .background(Color.black)
            )
        } else if view == "companion" || CompanionShotFixture.waitingViews.contains(view) {
            let seeded = CompanionShotFixture.store()
            CompanionNameShot.apply(to: seeded)
            CompanionShotFixture.seedWaiting(seeded, outer: store, view: view)
            content = AnyView(
                CompanionPanelView(renderSafe: true)
                    .environment(\.renderSafe, true)
                    .environmentObject(seeded)
                    .environmentObject(ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in }))
                    .environmentObject(CompanionPanelController(store: seeded, config: ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })))
                    .frame(width: CompanionPanelController.size.width, height: CompanionPanelController.size.height)
            )
        } else if view == "blocks" {
            let demo = """
            Here's how Openda's output stacks up, and why the Juventus dip is system, not talent. [1]

            ```vera:stats
            {"cards":[{"value":"33","label":"goals","sub":"69 Bundesliga games"},{"value":"0.23","label":"G+A / 90","sub":"at Juventus"},{"value":"6.64","label":"xG","sub":"this season"}]}
            ```

            | Club | Goals | Apps | Mins/Goal |
            | --- | --- | --- | --- |
            | Leipzig | 14 | 20 | 128 |
            | Juventus | 2 | 34 | 1500 |

            ```vera:chart
            {"type":"groupedBar","title":"League goals by season","yLabel":"goals","series":[{"name":"Openda","points":[{"x":"22-23","y":11},{"x":"23-24","y":14},{"x":"24-25","y":2}]}]}
            ```

            Bottom line: a system that fit his runs, and one that didn't. [1,2]
            """
            let demoSources = [PulseSource(n: 1, title: "BBC Sport", url: "https://www.bbc.co.uk/sport"),
                               PulseSource(n: 2, title: "The Athletic", url: "https://theathletic.com")]
            content = AnyView(
                VStack(alignment: .leading, spacing: 16) {
                    MessageRow(message: Message(role: .assistant, text: demo, sources: demoSources))
                }
                .padding(24).frame(width: size.width, height: size.height, alignment: .top)
                .background(Theme.bg).environmentObject(store)
            )
        } else if view.hasPrefix("chats-image-save") {
            content = AnyView(ArtifactShotFixture.chatImage(variant: view)
                .frame(width: size.width, height: size.height).background(Theme.conversationBackground)
                .environment(\.renderSafe, true).environmentObject(store))
        } else if view == "image-placeholder" {
            func activity(_ id: String, _ step: Int, size: String = "1024x1024") -> NativeToolActivity {
                NativeToolActivity(
                    id: id, toolID: NativeImageTools.toolID, name: NativeImageTools.toolName,
                    title: NativeImageTools.title, round: 1, request: "{\"prompt\":\"a cabin in the snow\",\"size\":\"\(size)\"}",
                    result: nil, state: .pending, confirmationRequired: false,
                    progress: NativeToolProgress(completed: step, total: 40, label: "Step \(step) of 40"))
            }
            content = AnyView(
                HStack(alignment: .top, spacing: 24) {
                    ImageGenerationPlaceholder(activity: activity("dots", 10), onCancel: {}, effectOverride: .dots, frozenTime: 1.3)
                    ImageGenerationPlaceholder(activity: activity("raster", 22), onCancel: {}, effectOverride: .raster, frozenTime: 2.1)
                    ImageGenerationPlaceholder(activity: activity("mosaic", 31), onCancel: {}, effectOverride: .mosaic, frozenTime: 0.7)
                    ImageGenerationPlaceholder(activity: activity("tall", 4, size: "256x2048"), onCancel: {}, effectOverride: .dots, frozenTime: 0.2)
                }
                .padding(28).frame(width: size.width, height: size.height, alignment: .topLeading)
                .background(Theme.bg).environmentObject(store)
            )
        } else if view == "copy-feedback" {
            let still = CopyFeedback(clipboard: CopyClipboard(writeText: { _ in true }, writeImage: { _ in true }), schedule: { _, _ in }, announce: { _ in })
            still.copy("copied") { .text("A reply") }
            still.copy("unread") { .unavailable(CopyOutcome.unreadableFile) }
            func control(_ id: String, _ icon: InterfaceIcon, _ line: String) -> some View {
                VStack(alignment: .leading, spacing: 10) {
                    Text(line).font(.system(size: ConversationMetrics.bodySize)).foregroundStyle(Theme.warmTextPrimary)
                    HStack(spacing: 14) {
                        InterfaceIconView(icon: icon, size: InterfaceIconSize.regular).foregroundStyle(Theme.warmTextSecondary)
                            .frame(width: 24, height: 20)
                            .copyFeedback(still, id: id, placement: .after)
                        Spacer()
                    }
                }
            }
            content = AnyView(
                VStack(alignment: .leading, spacing: 34) {
                    control("copied", .tick, "The schedule is set for Monday at nine.")
                    control("unread", .copy, "Spring planting notes")
                    control("idle", .copy, "A reply nobody has copied yet.")
                }
                .padding(28).frame(width: 520, height: 300, alignment: .topLeading)
                .background(Theme.conversationBackground).environment(\.renderSafe, true).environmentObject(store)
            )
        } else if view == "tool-activity" {
            let activities = [
                NativeToolActivity(
                    id: "pending", toolID: "apple-reminders", name: "apple_reminders_list",
                    title: "List reminders", round: 1, request: "{\"list\":\"Errands\"}",
                    result: nil, state: .pending, confirmationRequired: false),
                NativeToolActivity(
                    id: "success", toolID: "apple-reminders", name: "apple_reminders_create",
                    title: "Create reminder", round: 1, request: "{\"list\":\"Errands\",\"title\":\"Pick up milk\"}",
                    result: "{\"reminder\":{\"title\":\"Pick up milk\"}}", state: .succeeded,
                    confirmationRequired: false),
                NativeToolActivity(
                    id: "failure", toolID: "apple-reminders", name: "apple_reminders_complete",
                    title: "Complete reminder", round: 2, request: "{\"id\":\"missing\"}",
                    result: "{\"error\":\"Reminder not found\"}", state: .failed,
                    confirmationRequired: true),
            ]
            content = AnyView(
                VStack(alignment: .leading, spacing: 16) {
                    MessageRow(message: Message(
                        role: .assistant,
                        text: "I checked Apple Reminders and kept the completed and failed activity visible.",
                        toolActivities: activities))
                }
                .padding(28).frame(width: size.width, height: size.height, alignment: .top)
                .background(Theme.bg).environmentObject(store)
            )
        } else if view == "chat-media" {
            let swatch = NSImage(size: NSSize(width: 320, height: 240), flipped: false) { rect in
                NSGradient(colors: [NSColor(calibratedRed: 0.72, green: 0.45, blue: 0.2, alpha: 1),
                                    NSColor(calibratedRed: 0.13, green: 0.16, blue: 0.26, alpha: 1)])?
                    .draw(in: rect, angle: 60)
                return true
            }
            let sent = MessageAttachment(
                name: "bookshelf.png", ext: "PNG", isImage: true,
                thumbnailData: swatch.pngData, fileName: "demo.png", mime: "image/png")
            let missing = MessageAttachment(
                name: "missing.heic", ext: "HEIC", isImage: true, fileName: "gone.heic", mime: "image/heic")
            content = AnyView(
                VStack(alignment: .leading, spacing: 16) {
                    MessageRow(message: Message(
                        role: .user, text: "What do you make of these shelves?",
                        attachments: [sent, missing]))
                    MessageRow(message: Message(
                        role: .assistant,
                        text: "The first photo shows a sturdy setup; the second image didn't come through, so I described what I could see."))
                    AuthedAsyncImage(url: "/pulse/media/unreachable.jpg", natural: true, placeholderHeight: 160)
                        .frame(width: 320)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .padding(24).frame(width: size.width, height: size.height, alignment: .topLeading)
                .background(Theme.bg).environmentObject(store)
            )
        } else if view == "pulse-chat" {
            let card = PulseCard.deepMock()
            content = AnyView(
                VStack(alignment: .leading, spacing: 16) {
                    MessageRow(message: Message(role: .assistant, text: card.body, pulse: card))
                    MessageRow(message: Message(role: .user, text: "Who would you target to replace Anderson?"))
                }
                .padding(24)
                .frame(width: size.width, height: size.height, alignment: .top)
                .background(Theme.bg)
                .environmentObject(store)
            )
        } else if view == "integrations-sign-in", let seed = Optional(IntegrationsShotFixture.store(variant: "integrations-signed-in")) {
            seed.config.nativeMCP.authority.access.replaceServers(seed.config.nativeMCP.servers.map(\.configuration))
            content = AnyView(
                Group {
                    if let review = seed.config.nativeMCP.beginOAuthReview(IntegrationsShotFixture.wikiID) {
                        NativeMCPOAuthReviewEditor(manager: seed.config.nativeMCP, review: review)
                    }
                }
                .background(Theme.surface)
                .frame(width: size.width, height: size.height)
                .background(Theme.bg)
                .environment(\.renderSafe, true)
            )
        } else if view.hasPrefix("integrations-manage"), let seed = integrationsSeed {
            content = AnyView(
                IntegrationsManageSheet(target: IntegrationsManageTarget(id: ["integrations-manage-reports", "integrations-manage-rules", "integrations-manage-allowed"].contains(view) ? IntegrationsShotFixture.reportsID : IntegrationsShotFixture.codeID),
                                        filled: ["integrations-manage-reports", "integrations-manage-rules", "integrations-manage-allowed"].contains(view)
                                            ? seed.config.nativeMCPServerRows.first { $0["id"] as? String == IntegrationsShotFixture.reportsID } ?? IntegrationsShotFixture.reportsRow
                                            : IntegrationsShotFixture.codeRow,
                                        advancedOpen: view == "integrations-manage-advanced",
                                        changingAddress: view == "integrations-manage-address") { _ in }
                    .background(Theme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline, lineWidth: 1))
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
                    .environment(\.renderSafe, true)
                    .environmentObject(seed.store)
                    .environmentObject(seed.config)
            )
        } else if view.hasPrefix("integrations-detail"), let seed = integrationsSeed {
            content = AnyView(
                IntegrationsDetailSheet(manager: seed.config.nativeMCP, target: IntegrationsShotFixture.detail(view, seed: seed))
                    .background(Theme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline, lineWidth: 1))
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
                    .environment(\.renderSafe, true)
                    .environmentObject(seed.store)
                    .environmentObject(seed.config)
            )
        } else if view.hasPrefix("integrations-install"), let seed = integrationsSeed, let draft = IntegrationsShotFixture.installDraft(view) {
            content = AnyView(
                IntegrationsInstallSheet(draft: draft, writesOpen: view == "integrations-install-open") { _ in }
                    .background(Theme.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.hairline, lineWidth: 1))
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
                    .environment(\.renderSafe, true)
                    .environmentObject(seed.store)
                    .environmentObject(seed.config)
            )
        } else if view == "settings-endpoints-empty" {
            EndpointsShot.render(to: path, appearance: appearance)
            return
        } else if view == "settings" {
            content = AnyView(
                SettingsShotView()
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view.hasPrefix("settings-native-") {
            content = AnyView(
                NativeSettingsShotView(variant: view)
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view.hasPrefix("settings-advanced") {
            content = AnyView(
                AdvancedControlsShotView(variant: view)
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view == "prompt-library" {
            content = AnyView(
                PromptLibraryShotView(variant: view)
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view == "onboarding" {
            content = AnyView(
                OnboardingShotView()
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view == "update" {
            content = AnyView(
                UpdateShotView()
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view == "brand-gallery" {
            content = AnyView(
                TandemMotionGalleryView(renderSafe: true)
                    .frame(width: size.width, height: size.height, alignment: .top)
                    .clipped()
                    .background(Theme.bg)
            )
        } else if view == "brand-marks" {
            content = AnyView(
                ShotBrandMarks()
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view == "companion-picker" {
            let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(),
                                     readConfiguration: { CompanionNameShot.name(environment: ProcessInfo.processInfo.environment).map { ["assistant_name": $0] } ?? [:] },
                                     writeConfiguration: { _ in })
            let fixture = CompanionAppearanceFixtureStore()
            fixture.stored = CompanionAppearance(shape: .fold, color: .periwinkle)
            content = AnyView(
                CompanionAppearancePicker(config: config, store: fixture, renderSafe: true)
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view == "companion-states-small" {
            content = AnyView(
                ShotCompanionStates(figure: 20)
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view == "companion-states" {
            content = AnyView(
                ShotCompanionStates()
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view.hasPrefix("memory-") {
            content = AnyView(
                NativeMemoryShotSurface(variant: view)
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view == "result-failed-overview" || view == "result-failed-detail" {
            _ = NativeTaskDeliveryShot.seed(store, view: view)
            let model = store.companionOverviewModel()
            let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
            content = AnyView(
                CompanionThreadPanel(fixed: model, selectedID: view == "result-failed-detail" ? model.activity.first?.id : nil)
                    .environment(\.renderSafe, true).environmentObject(store).environmentObject(config)
                    .padding(20)
                    .frame(width: size.width, height: size.height, alignment: .top).background(Theme.bg)
            )
        } else if NativeTaskDeliveryShot.views.contains(view) {
            let section = NativeTaskDeliveryShot.seed(store, view: view)
            let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
            content = AnyView(
                ShotView(store: store, section: section, dotHeader: false, height: size.height,
                         transcript: store.selected?.messages ?? [], width: size.width)
                    .environment(\.renderSafe, true)
                    .environment(\.scheduleChat, store.selected?.originType == ChatStore.scheduleOriginType)
                    .environmentObject(store)
                    .environmentObject(config)
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view == "companion-saved-detail", let delivered = try? OngoingWorkFixture.deliveredDocumentStore() {
            let model = CompanionOverviewModel(name: CompanionSubject(CompanionNameShot.name(environment: ProcessInfo.processInfo.environment)).leading, rules: "", paused: false,
                                               activity: [delivered.item], outputs: [])
            let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
            content = AnyView(
                CompanionThreadPanel(fixed: model, selectedID: delivered.item.id)
                    .environment(\.renderSafe, true).environmentObject(delivered.store).environmentObject(config)
                    .padding(20)
                    .frame(width: size.width, height: size.height, alignment: .top).background(Theme.bg)
            )
        } else if view == "companion-activity-detail" {
            let fixture = OngoingWorkFixture.store()
            let reference = fixture.nativeTaskReferences.last!
            let display = try! NativeTaskProjection.display(reference: reference, snapshot: reference.snapshot)
            let item = CompanionOverviewModel.taskItem(card: display.card, reference: reference, decision: nil,
                                                       hasArtifact: true, date: Date())
            let model = CompanionOverviewModel(name: CompanionSubject(CompanionNameShot.name(environment: ProcessInfo.processInfo.environment)).leading, rules: "", paused: false,
                                               activity: [item], outputs: [])
            let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
            content = AnyView(
                CompanionThreadPanel(fixed: model, selectedID: item.id)
                    .environment(\.renderSafe, true).environmentObject(fixture).environmentObject(config)
                    .padding(20)
                    .frame(width: size.width, height: size.height, alignment: .top).background(Theme.bg)
            )
        } else if ["companion-aside-detail", "companion-going-detail", "companion-changed-detail", "companion-newer-detail"].contains(view) {
            let fixture = OngoingWorkFixture.asideStore()
            let position = ["companion-going-detail": 0, "companion-aside-detail": 1,
                            "companion-changed-detail": 2, "companion-newer-detail": 3][view] ?? 0
            let items = OngoingWorkFixture.asideItems(fixture)
            let item = items[position]
            let model = CompanionOverviewModel(name: CompanionSubject(CompanionNameShot.name(environment: ProcessInfo.processInfo.environment)).leading, rules: "", paused: false,
                                               activity: items, outputs: [])
            let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
            content = AnyView(
                CompanionThreadPanel(fixed: model, selectedID: item.id)
                    .environment(\.renderSafe, true).environmentObject(fixture).environmentObject(config)
                    .padding(20)
                    .frame(width: size.width, height: size.height, alignment: .top).background(Theme.bg)
            )
        } else if ["companion-profile-closed", "companion-profile-open", "companion-profile-aside", "companion-profile-empty", "companion-profile-unnamed",
                    "companion-profile-closed-narrow", "companion-profile-open-narrow"].contains(view) {
            NativeDotShotFixture.populate(store, paused: false, setupCompleted: true)
            if view == "companion-profile-unnamed" { store.adoptAssistantName(nil) }
            let filled = ["companion-profile-open", "companion-profile-aside", "companion-profile-closed", "companion-profile-open-narrow",
                          "companion-profile-closed-narrow"].contains(view)
            let model = filled ? CompanionOverviewFixture.profileModel(name: store.companion.leading,
                                                                       extraTasks: view == "companion-profile-aside" ? OngoingWorkFixture.asideItems(OngoingWorkFixture.asideStore()) : [])
                : CompanionOverviewModel.build(name: store.companion.leading, profile: store.dotProfile,
                                               rules: "", activity: [], results: [],
                                               lastMessage: store.conversations.first { $0.id == store.veraThreadID }?.messages.last?.createdAt)
            let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
            content = AnyView(
                ShotView(store: store, section: .vera, dotHeader: false, companionPanel: model, companionSelection: nil,
                         companionProfileOpen: !view.hasPrefix("companion-profile-closed"),
                         companionNewSince: Date().addingTimeInterval(-CompanionOverviewFixture.newSinceMinutes * 60),
                         height: size.height, width: size.width)
                    .environment(\.renderSafe, true)
                    .environmentObject(store)
                    .environmentObject(config)
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view == "top-bar-menu" {
            content = AnyView(TopBarMenuProposal(cards: ConversationTopBarShot.cards())
                .frame(width: size.width, height: size.height))
        } else if view == "top-bar-menu-chat" || view == "top-bar-menu-project" {
            let title = view == "top-bar-menu-chat" ? "A chat" : "A chat in a project"
            content = AnyView(TopBarMenuProposal(cards: ConversationTopBarShot.cards().filter { $0.title == title })
                .padding(24).frame(width: size.width, height: size.height, alignment: .topLeading))
        } else if ["companion-thread", "companion-thread-collapsed", "companion-thread-unnamed", "companion-working-one", "companion-working-three", "companion-working-two-left", "companion-working-writing", "companion-working-changing", "companion-working-attention", "companion-thread-empty", "companion-thread-error", "companion-introduction", "companion-refinement", "vera-setup"].contains(view) {
            let introduction = view == "companion-introduction" || view == "vera-setup"
            let refinement = view == "companion-refinement"
            let populated = view != "companion-thread-empty" && view != "companion-thread-error"
            NativeDotShotFixture.populate(store, paused: false, setupCompleted: true)
            if CompanionShotFixture.workingViews.contains(view) { CompanionShotFixture.seedWorking(store, view: view) }
            if view == "companion-thread-unnamed" { store.adoptAssistantName(nil) }
            if view == "companion-thread-error" { store.chatConfigurationError = "Messages couldn’t load. Try opening the conversation again." }
            if !populated, let id = store.veraThreadID, let index = store.conversations.firstIndex(where: { $0.id == id }) {
                store.conversations[index].messages = []
            }
            if introduction || refinement, let id = store.veraThreadID, let index = store.conversations.firstIndex(where: { $0.id == id }) {
                store.conversations[index].messages = [Message(role: .assistant, text: introduction
                    ? "Hi, I'm Ada. What would you like to call me?"
                    : "Would it help if I focused the weekly greenhouse note on what needs your attention?")]
                if introduction { store.dotProfile = NativeDotProfile() }
            }
            let model = populated && !introduction && !refinement ? CompanionOverviewFixture.model(name: store.companion.leading)
                : CompanionOverviewModel.build(name: store.companion.leading, profile: store.dotProfile,
                                               rules: store.companionRulesSummary, activity: [], results: [])
            let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in })
            content = AnyView(
                ShotView(store: store, section: .vera, emptyChat: !populated, collapsedSidebar: view == "companion-thread-collapsed",
                         dotHeader: false, companionPanel: model, companionSelection: nil, height: size.height)
                    .environment(\.companionLiveState, CompanionStateMapper.state(CompanionPresence.snapshot(store: store)))
                    .environment(\.renderSafe, true)
                    .environmentObject(store)
                    .environmentObject(config)
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else if view == "scheduled-editor" {
            store.adoptAssistantName(NativeDotShotFixture.name)
            var draft = NativeScheduleDraft()
            draft.workerType = NativeSchedule.companionWorkerType
            draft.owner = .dot
            draft.title = NativeScheduleShotFixture.anythingElseTitle
            draft.instruction = NativeScheduleShotFixture.anythingElseInstruction
            content = AnyView(
                ScheduleEditor(target: .new, draft: draft, onSave: { _ in })
                    .environment(\.renderSafe, true)
                    .environmentObject(store)
                    .padding(.leading, 30)
                    .padding(.top, 19)
                    .frame(width: size.width, height: size.height, alignment: .topLeading)
                    .background(Theme.bg)
            )
        } else if view == "vera-header" {
            NativeDotShotFixture.populate(store, paused: true, setupCompleted: true)
            content = AnyView(
                ShotView(store: store, section: .vera, dotHeader: true)
                    .environment(\.renderSafe, true)
                    .environmentObject(store)
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        } else {
            let section: AppSection
            switch view {
            case "vera":
                section = .vera
                store.ensureVeraThread()
                store.openVeraThread()
            case "chats", "chats-dictating", "chats-streaming", "chats-mentions", "chats-jump", "chats-folder", "chats-folder-missing", "chats-folder-offline", "chats-folder-denied", "chats-command", "chats-schedule",
                 "conversation-work", "conversation-narrow": section = .chat
            case "projects", "projects-empty": section = .projects
            case "artifacts", "artifacts-image", "artifacts-file-change", "artifacts-trashed", "artifacts-empty",
                 "artifacts-filter-images", "artifacts-no-results", "artifacts-saved", "artifacts-save-failed",
                 "artifacts-save-missing", "artifacts-cited-code", "artifacts-recovered", "artifacts-sources-open",
                 "artifacts-ambiguous", "artifacts-cited-code-narrow", "artifacts-recovered-narrow", "artifacts-collapsed": section = .artifacts
            case "scheduled", "scheduled-paused", "scheduled-caught-up", "scheduled-anything": section = .scheduled
            case "integrations", "integrations-public", "integrations-empty", "integrations-changes", "integrations-reports", "integrations-reconnecting", "integrations-failed", "integrations-signed-in", "integrations-locked",
                 "integrations-public-installed", "integrations-no-match", "integrations-states", "integrations-listed", "integrations-wide", "integrations-long", "integrations-long-narrow", "integrations-narrow", "integrations-menu": section = .integrations
            case "memory": section = .memory
            case "companion-connection":
                section = .vera
                store.ensureVeraThread()
                store.openVeraThread()
            case "document-beside-companion": section = .vera
            default: section = .chat
            }
            store.section = section
            if ConversationTopBarShot.titledViews.contains(view) { ConversationTopBarShot.seedTitledChat(store) }
            if view == "scheduled" || view == "scheduled-paused" || view == "scheduled-caught-up" || view == "scheduled-anything" {
                NativeScheduleShotFixture.populate(store, assistantPaused: view == "scheduled-paused", caughtUp: view == "scheduled-caught-up",
                                                   anythingElse: view == "scheduled-anything")
            }
            content = AnyView(
                ShotView(store: store, section: section,
                         emptyChat: view == "empty" || view == "attach" || view == "sidebar-collapsed" || view == "companion-connection",
                         needsConnection: view == "companion-connection",
                         attachDemo: view == "attach",
                         streaming: view == "chats-streaming",
                         folder: view.hasPrefix("chats-folder"),
                         folderState: view == "chats-folder-missing" ? .missing : view == "chats-folder-offline" ? .offline("Notes")
                             : view == "chats-folder-denied" ? .denied : .usable,
                         command: view == "chats-command",
                         schedule: view == "chats-schedule",
                         collapsedSidebar: view == "sidebar-collapsed" || view == "chat-collapsed" || view == "artifacts-collapsed" || view == "chat-fullscreen",
                         fullScreenShot: view == "chat-fullscreen",
                         mentions: view == "chats-mentions",
                         jumpToLatest: view == "chats-jump",
                         height: WorkDocumentShot.views.contains(view) ? size.height : 760,
                         artifactSelection: artifactSeed?.selection,
                         artifactFilter: artifactSeed?.filter ?? .all,
                         artifactSearch: artifactSeed?.search ?? "",
                         artifactNotice: artifactSeed?.notice,
                         projectSelection: projectSeed?.selection,
                         integrationsSeed: integrationsSeed,
                         workColumn: view == "conversation-work",
                         workCollapsed: view == "conversation-narrow",
                         voiceAvailability: ComposerVoiceAvailability(dictation: view == "chats-dictating", voiceChat: view == "chats-dictating"),
                         dictating: view == "chats-dictating",
                         width: size.width)
                    .environment(\.renderSafe, true)
                    .environment(\.sourcesListExpanded, view == "artifacts-sources-open")
                    .environmentObject(store)
                    .environmentObject(integrationsSeed?.config ?? ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { [:] }, writeConfiguration: { _ in }))
                    .overlay(alignment: .topLeading) {
                        if view == "integrations-menu", let seed = integrationsSeed, let server = seed.config.nativeMCP.servers.first(where: { $0.id == seed.selection }) {
                            IntegrationsMenuShot(actions: IntegrationsPageModel.menu(seed.config.nativeMCP.connection(server))).padding(.leading, 705).padding(.top, 388)
                        }
                    }
                    .frame(width: size.width, height: size.height)
                    .background(Theme.bg)
            )
        }

        let renderer = ImageRenderer(content: content.environment(\.colorScheme, scheme)
            .environment(\.companionName, store.companionDisplayName))
        renderer.scale = 2.0
        guard let nsImage = renderer.nsImage,
              let tiff = nsImage.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            CompanionShotFixture.removeLeftovers()
            FileHandle.standardError.write(Data("render failed\n".utf8))
            exit(1)
        }
        CompanionShotFixture.removeLeftovers()
        do {
            try png.write(to: AppLocations.checkedOutput(path))
            print("wrote \(path)")
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("write failed: \(error)\n".utf8))
            exit(1)
        }
    }
}

/// Render-safe mirror of the Settings window (ImageRenderer can't draw live TextFields or the
/// tabbed Settings chrome) — Connection tab with sample values and an inline test result.
struct SettingsShotView: View {
    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 3) {
                    shotTab("Endpoints", "link", active: true)
                    shotTab("Model", "cpu", active: false)
                    shotTab("Persona", "text.quote", active: false)
                    shotTab("Tools", "wrench.and.screwdriver", active: false)
                }
                .padding(3).background(Theme.bg).clipShape(RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.hairline, lineWidth: 1))

                VStack(alignment: .leading, spacing: 10) {
                    Text("SAVED ENDPOINTS").font(.system(size: 10, weight: .semibold)).tracking(0.5)
                        .foregroundStyle(Theme.textSecondary)
                    fieldRow("Endpoint", "Home model server")
                    fieldRow("Base URL", "https://models.example/v1")
                    fieldRow("API key", "Saved in Mac keychain")
                    HStack(spacing: 10) {
                        Text("Add endpoint").font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 12).padding(.vertical, 5)
                            .background(Theme.surfaceHover).clipShape(RoundedRectangle(cornerRadius: 6))
                        Text("API keys stay out of chat history and the settings file.")
                            .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                        Spacer()
                    }
                }
                HStack {
                    Text("Saved").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Text("Save").font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 14).padding(.vertical, 5)
                        .background(Theme.accent.opacity(0.9)).foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(22).frame(width: 560)
            .background(Theme.surface).clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.hairline, lineWidth: 1))
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Theme.textPrimary)
        .environment(\.colorScheme, .dark)
    }

    private func shotTab(_ title: String, _ icon: String, active: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 11, weight: .medium))
            Text(title).font(.system(size: 12, weight: .medium))
        }
        .foregroundStyle(active ? Theme.textPrimary : Theme.textSecondary)
        .frame(maxWidth: .infinity).padding(.vertical, 5)
        .background(active ? Theme.surfaceHover : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 7))
    }

    private func fieldRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            Text(label).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                .frame(width: 90, alignment: .trailing)
            Text(value).font(.system(size: 12))
                .padding(.horizontal, 8).padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.bg).clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.hairline, lineWidth: 1))
        }
    }
}

struct AdvancedControlsShotView: View {
    let variant: String

    private var restricted: Bool { variant.hasSuffix("restricted") }
    private var model: String { "qwen3-30b-a3b" }
    private var profile: ModelCapabilityProfile {
        ModelCapabilityProfile(
            acceptsImages: false, supportsTools: true, supportsStreaming: !restricted,
            maxImagesPerRequest: 0, supportsReasoning: !restricted)
    }
    private var overrides: ModelParameterOverrides {
        var values: [ModelParameterID: ModelParameterValue] = [
            .temperature: .number(0.6),
            .maxOutputTokens: .integer(2048),
        ]
        if !restricted {
            values[.reasoningEffort] = .choice("high")
            values[.streaming] = .flag(false)
        }
        return ModelParameterOverrides(
            values: values,
            custom: [CustomModelParameter(
                id: "shot", key: "repetition_penalty", kind: .number, raw: "1.05")])
    }
    private var trace: NativeRequestTrace {
        let options = NativeChatRequestOptions.resolve(
            overrides: overrides, profile: profile,
            savedTemplateKwargs: nil, environmentTemplateKwargs: nil)
        return NativeRequestTrace.make(
            model: model,
            streaming: profile.supportsStreaming && (options.streamingOverride ?? true),
            options: options, timestamp: Date())
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                    Text("Advanced controls").font(.system(size: 13, weight: .medium))
                    Text("\(overrides.values.count + overrides.custom.count) overridden")
                        .font(.system(size: 11)).foregroundStyle(Theme.accent)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(Theme.accent.opacity(0.15)).clipShape(Capsule())
                    Spacer()
                }
                Text("These settings apply to \(model) on this endpoint only. A control left at its endpoint default is never sent, so the endpoint keeps its own behavior.")
                    .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                ForEach(
                    [ModelParameterGroup.sampling, .tokens, .reasoning, .streamingContext],
                    id: \.self
                ) { group in
                    groupBox(group)
                }
                providerBox
                traceBox
            }
            .padding(22).frame(width: 660)
            .background(Theme.surface).clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.hairline, lineWidth: 1))
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Theme.textPrimary)
    }

    @ViewBuilder private func groupBox(_ group: ModelParameterGroup) -> some View {
        let declarations = ModelParameterCatalog.all.filter { $0.group == group }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(group.label).font(.system(size: 12, weight: .semibold))
                Spacer()
                if declarations.contains(where: { overrides.values[$0.id] != nil }) {
                    Text("Reset group").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
            }
            ForEach(declarations) { declaration in
                row(declaration)
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bg).clipShape(RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private func row(_ declaration: ModelParameterDeclaration) -> some View {
        let value = overrides.values[declaration.id]
        let supported = declaration.capability.supported(by: profile)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(declaration.name).font(.system(size: 12, weight: .medium))
                Text(declaration.scope.label)
                    .font(.system(size: 9, weight: .medium)).foregroundStyle(Theme.textSecondary)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Theme.textSecondary.opacity(0.12)).clipShape(Capsule())
                Spacer()
                if !supported {
                    Text("Unavailable").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                } else if let value {
                    Text(value.display).font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.accent)
                    Text("Reset").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                } else {
                    Text("Endpoint default").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    Text("Override").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
            }
            if !supported {
                Text(declaration.capability.requirement)
                    .font(.system(size: 11)).foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder private var providerBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(ModelParameterGroup.provider.label).font(.system(size: 12, weight: .semibold))
            Text("Custom parameters travel in the request's chat template kwargs object, the escape hatch for provider-specific knobs the controls above do not model.")
                .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
            HStack(spacing: 8) {
                Text("repetition_penalty").font(.system(size: 11, design: .monospaced))
                Text("Number").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                Text("1.05").font(.system(size: 11, design: .monospaced)).foregroundStyle(Theme.accent)
                Spacer()
                Text("Sent as chat_template_kwargs.repetition_penalty")
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bg).clipShape(RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private var traceBox: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Last request").font(.system(size: 12, weight: .semibold))
            ForEach(trace.items) { item in
                HStack(spacing: 8) {
                    Text(item.key).font(.system(size: 11, design: .monospaced))
                    Text(item.value).font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Text(item.source).font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
                    Text(item.destination)
                        .font(.system(size: 10)).foregroundStyle(Theme.textSecondary.opacity(0.7))
                }
            }
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bg).clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct NativeSettingsShotView: View {
    let variant: String

    private var tab: String {
        if variant.hasSuffix("persona") { return "Persona" }
        if variant.hasSuffix("tools") { return "Tools" }
        return "Model"
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 3) {
                    shotTab("Endpoints", "link")
                    shotTab("Model", "cpu")
                    shotTab("Persona", "text.quote")
                    shotTab("Tools", "wrench.and.screwdriver")
                }
                .padding(3).background(Theme.bg).clipShape(RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.hairline, lineWidth: 1))
                bodyContent
                HStack {
                    Spacer()
                    Text("Save").font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 14).padding(.vertical, 5)
                        .background(Theme.accent.opacity(0.9)).foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(22).frame(width: 620)
            .background(Theme.surface).clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.hairline, lineWidth: 1))
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Theme.textPrimary)
    }

    @ViewBuilder private var bodyContent: some View {
        if tab == "Persona" {
            VStack(alignment: .leading, spacing: 10) {
                Text("PROMPT LIBRARY").font(.system(size: 10, weight: .semibold)).tracking(0.5)
                    .foregroundStyle(Theme.textSecondary)
                Text(NativeChatSettings.defaultSystemPrompt)
                    .font(.system(size: 13)).padding(12).frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
                    .background(Theme.bg).clipShape(RoundedRectangle(cornerRadius: 8))
                HStack { Spacer(); Text("View full prompt · History · Export") }
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
        } else if tab == "Tools" {
            VStack(alignment: .leading, spacing: 12) {
                Text("TOOLS").font(.system(size: 10, weight: .semibold)).tracking(0.5)
                    .foregroundStyle(Theme.textSecondary)
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.square.fill").foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Apple Reminders").font(.system(size: 12, weight: .medium))
                        Text("Reads and updates your reminder lists.")
                            .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Text("Enabled").font(.system(size: 10, weight: .medium)).foregroundStyle(Theme.accent)
                }
                .padding(10).background(Theme.bg).clipShape(RoundedRectangle(cornerRadius: 8))
                Text("UNAVAILABLE").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                unavailable("Connected services", "Connected services are managed under Plugins.")
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text("CHOOSE A MODEL").font(.system(size: 10, weight: .semibold)).tracking(0.5)
                    .foregroundStyle(Theme.textSecondary)
                HStack {
                    Text("Home model server").font(.system(size: 12, weight: .medium))
                    Spacer()
                    Text("Refresh model list").font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .background(Theme.surfaceHover).clipShape(RoundedRectangle(cornerRadius: 6))
                }
                if variant.hasSuffix("error") {
                    Label("Authentication failed. Check the API key, save it, then retry.", systemImage: "lock.trianglebadge.exclamationmark")
                        .font(.system(size: 12)).foregroundStyle(.red)
                } else {
                    Label("Loaded 3 model identifiers.", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12)).foregroundStyle(.green)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("SELECTED MODEL").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.textSecondary)
                    Text("qwen3-30b-a3b").font(.system(.body, design: .monospaced))
                    Text("You chose this model.").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.bg).clipShape(RoundedRectangle(cornerRadius: 8))
                ForEach(["qwen3-30b-a3b", "qwen3-coder-30b", "qwen3-vl-8b"], id: \.self) { model in
                    HStack {
                        Image(systemName: model == "qwen3-30b-a3b" ? "checkmark.circle.fill" : "circle")
                        Text(model).font(.system(.body, design: .monospaced))
                        Spacer()
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func shotTab(_ title: String, _ icon: String) -> some View {
        HStack(spacing: 5) { Image(systemName: icon); Text(title) }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(title == tab ? Theme.textPrimary : Theme.textSecondary)
            .frame(maxWidth: .infinity).padding(.vertical, 5)
            .background(title == tab ? Theme.surfaceHover : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 7))
    }

    private func unavailable(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: "minus.circle")
            Text(detail).font(.system(size: 11)).foregroundStyle(.orange)
        }
        .padding(9).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.bg).clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// Render-safe mirror of the first-run onboarding sheet.
struct OnboardingShotView: View {
    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    VeraMark(size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Set up Tandem").font(.system(size: 20, weight: .semibold))
                        Text("Connect a model. Memory is optional and can be set up later in Settings.")
                            .font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    }
                }
                HStack(spacing: 8) {
                    step("1", "Endpoint", done: true)
                    Divider().frame(width: 14, height: 1)
                    step("2", "Model", done: false)
                    Divider().frame(width: 14, height: 1)
                    step("3", "Persona", done: false)
                    Divider().frame(width: 14, height: 1)
                    step("4", "Tools", done: false)
                }
                VStack(alignment: .leading, spacing: 10) {
                    fieldRow("Saved name", "Home model server")
                    fieldRow("Model endpoint", "https://models.example/v1")
                    fieldRow("API key (optional)", "Saved in Mac keychain")
                    HStack(spacing: 10) {
                        Text("Add endpoint").font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 12).padding(.vertical, 5)
                            .background(Theme.surfaceHover).clipShape(RoundedRectangle(cornerRadius: 6))
                        Text("You can save more endpoints later in Settings.")
                            .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                        Spacer()
                    }
                }
                HStack {
                    Spacer()
                    Text("Skip for now").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                    Text("Continue").font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(Theme.accent.opacity(0.9)).foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(24).frame(width: 480)
            .background(Theme.surface).clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.hairline, lineWidth: 1))
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Theme.textPrimary)
    }

    private func step(_ number: String, _ title: String, done: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(number).circle.fill")
            Text(title)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(done ? Theme.accent : Theme.textSecondary)
    }

    private func fieldRow(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.textSecondary)
            Text(value).font(.system(size: 12))
                .padding(.horizontal, 8).padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.bg).clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.hairline, lineWidth: 1))
        }
    }
}

/// Render-safe update surfaces: the sidebar banner (with a mock newer release) and the
/// About versions block with a minor-version mismatch showing.
@MainActor
struct UpdateShotView: View {
    private let checker: UpdateChecker

    init() {
        let c = UpdateChecker()
        c.available = ReleaseInfo(
            tag_name: "v0.2.0",
            html_url: "https://github.com/DisplacedForest/tandem/releases/latest",
            body: nil,
            assets: [.init(name: "Tandem.app.zip", browser_download_url: "https://example.invalid/Tandem.app.zip")])
        checker = c
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Sidebar banner").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textSecondary)
            UpdateBanner().environmentObject(checker).frame(width: 300)

            Text("Settings · About").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.textSecondary)
            VStack(alignment: .leading, spacing: 10) {
                HStack { Text("App").foregroundStyle(Theme.textSecondary); Spacer(); Text("0.1.0") }
                HStack { Text(AboutSettingsCopy.server).foregroundStyle(Theme.textSecondary); Spacer(); Text("0.2.0") }
                Label("App and server minor versions differ. Update the older side when convenient.",
                      systemImage: "exclamationmark.triangle")
                    .font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
            }
            .font(.system(size: 13))
            .padding(14).frame(width: 300)
            .background(Theme.surface).clipShape(RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.hairline, lineWidth: 1))

            Spacer(minLength: 0)
        }
        .padding(36)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(Theme.textPrimary)
        .environment(\.colorScheme, .dark)
    }
}

private struct ShotBrandMarks: View {
    private let markSizes: [CGFloat] = [16, 18, 22, 32, 44, 120]
    private let templateSizes: [CGFloat] = [16, 18, 22, 32]

    var body: some View {
        VStack(spacing: 0) {
            strip(dark: true)
            strip(dark: false)
        }
    }

    private func strip(dark: Bool) -> some View {
        HStack(alignment: .center, spacing: 22) {
            ForEach(markSizes, id: \.self) { size in
                TandemLogoMark(size: size)
            }
            Divider().frame(height: 60)
            ForEach(templateSizes, id: \.self) { size in
                Image(nsImage: TandemTemplate.image(pointSize: size))
                    .renderingMode(.template)
                    .foregroundStyle(dark ? Color.white : Color.black)
            }
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(dark ? Color(red: 0.07, green: 0.08, blue: 0.09) : Color(red: 0.96, green: 0.96, blue: 0.94))
    }
}

private struct ShotCompanionStates: View {
    private let appearance = CompanionAppearance(shape: .pebble, color: .sage)
    var figure: CGFloat = 120

    var body: some View {
        Grid(horizontalSpacing: 48, verticalSpacing: figure < 60 ? 24 : 36) {
            ForEach(0..<3, id: \.self) { row in
                GridRow {
                    ForEach(0..<3, id: \.self) { column in
                        cell(CompanionState.allCases[row * 3 + column])
                    }
                }
            }
        }
    }

    private func cell(_ state: CompanionState) -> some View {
        VStack(spacing: 14) {
            CompanionAvatarView(appearance: appearance, state: state, size: figure, renderSafe: true)
            Text(state.displayName)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
        }
    }
}

@MainActor
enum CompanionShotFixture {
    private static var leftovers: [URL] = []

    static func removeLeftovers() {
        for folder in leftovers { try? FileManager.default.removeItem(at: folder) }
        leftovers = []
    }

    static func store() -> ChatStore {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tandem-companion-shot-\(UUID().uuidString.lowercased())", isDirectory: true)
        leftovers.append(root)
        let artifacts = root.appendingPathComponent("artifacts", isDirectory: true)
        try? FileManager.default.createDirectory(at: artifacts, withIntermediateDirectories: true)
        guard let repository = try? LocalChatRepository(inMemory: true, artifactDirectory: artifacts) else { return ChatStore() }
        let store = ChatStore(
            nativeConfig: nil, nativeTransport: nil, repository: repository,
            attachmentStore: NativeAttachmentStore(directory: artifacts),
            artifactPersistenceEnabled: false)
        store.companionDefaults = AppLocations.scratchPreferences()
        store.ensureVeraThread()
        guard let id = store.veraThreadID, let index = store.conversations.firstIndex(where: { $0.id == id }) else { return store }
        let now = Date()
        store.conversations[index].messages = [
            Message(role: .user, text: "What did we decide about the greenhouse vents?", createdAt: now.addingTimeInterval(-600)),
            Message(role: .assistant, text: "We agreed to open them at 24 degrees and close them at dusk. The group wanted a short note so everyone follows the same routine.", createdAt: now.addingTimeInterval(-540)),
            Message(role: .user, text: "Draft the note for the group", createdAt: now.addingTimeInterval(-60)),
        ]
        store.setCompanionSeenReplyForTesting("")
        store.companionDraft = "Keep it to three lines"
        return store
    }
}

extension PulseCard {
    static func deepMock() -> PulseCard {
        let body = """
        I'm surfacing this because Ashvale's entire summer hinges on one number, and it happens to be a club record. [1]

        ```vera:stats
        {"cards":[{"value":"£70m","label":"reported fee","sub":"club record"},{"value":"34","label":"league apps","sub":"this season"},{"value":"7","label":"goal contributions"}]}
        ```

        Joe Carter is being lined up as potentially the most expensive sale in the club's history [1], with reported interest pushing toward the £70m mark after a breakout campaign in midfield. [2]

        [[img:1]]

        That fee reshapes the rebuild. With the window closing on September 1, the manager is said to favour reinvesting in one deep-lying playmaker rather than spreading the budget across three squad pieces. [2,3]

        ```vera:chart
        {"type":"bar","title":"Midfield minutes, 2025-26","yLabel":"mins","series":[{"name":"mins","points":[{"x":"Carter","y":2890},{"x":"Okafor","y":2100},{"x":"Reyes","y":2750}]}]}
        ```

        So what: if the Carter sale completes, the tell will be the reinvestment. Watch for a single marquee midfielder, not a scattering of depth signings. [3]
        """
        return PulseCard(
            id: "deep", title: "Ashvale's record-breaking summer", preview: "Carter sale could fund the rebuild.",
            subtitle: "Pulse", imageURL: "", tint: "#472f22",
            sourceList: [
                PulseSource(n: 1, title: "Ashvale eye club-record fee for Carter", url: "https://sport.example.com/ashvale-record-fee"),
                PulseSource(n: 2, title: "Inside Ashvale Rovers' transfer plan", url: "https://news.example.com/ashvale-transfer-plan"),
                PulseSource(n: 3, title: "The manager's midfield priority for the window", url: "https://local.example.com/midfield-priority"),
            ],
            inlineImages: [
                PulseInlineImage(n: 1, url: "", caption: "Joe Carter in midfield this season", sourceN: 2),
            ],
            body: body)
    }
}

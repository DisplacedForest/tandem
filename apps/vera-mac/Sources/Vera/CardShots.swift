import AppKit
import SwiftUI

struct CardShotChat {
    let messages: [Message]
    let confirmation: NativeToolConfirmationRequest
    var grants: [FolderGrant]? = nil
    var projectGrants: [FolderGrant] = []
    var projectName: String? = nil
}

@MainActor
enum CardShot {
    static let folder = "/Volumes/Notes/Greenhouse"
    static let engineURL = URL(string: "https://engine.test/api")!

    static func grantCard(_ variant: String, store: ChatStore) -> some View {
        let tool = IntegrationsShotFixture.changeDefinition(store)
        let said = "You can switch off the lights in Home Assistant without asking me first"
        let lights = NativeServiceGrantCandidate(tag: "shot", toolID: tool.id, tool: tool.service!, pinned: ["domain": .string("light")], free: ["name", "area"])
        var garage = tool.service!
        garage.host = "garage.test"
        let other = NativeServiceGrantCandidate(tag: "shot-garage", toolID: "shot-garage", tool: garage, pinned: ["domain": .string("light")], free: ["name"])
        var porch = tool.service!
        porch.host = "porch.test"
        let third = NativeServiceGrantCandidate(tag: "shot-porch", toolID: "shot-porch", tool: porch, pinned: ["domain": .string("light")], free: ["name"])
        var hosted = lights
        hosted.host = garage.host
        hosted.tool = garage
        let candidates = variant.hasSuffix("host") ? [hosted] : variant.hasSuffix("many") ? [lights, other, third] : variant.hasSuffix("choosing") ? [lights, other] : [lights]
        var grant = NativeServiceGrant(id: "shot", said: said, candidates: candidates)
        switch variant {
        case "card-grant-saved":
            grant.state = .saved
            grant.saved = NativeServiceGrants.record(lights, said: said, conversationID: nil, messageID: nil)
                .map { NativeServiceGrantCopy.placed(RuleRows.sentence($0, services: [lights.tool.service]), lights) }
        case "card-grant-declined": grant.state = .declined
        case "card-grant-stale": grant.state = .stale
        case "card-grant-unsaved": grant.failed = true
        default: break
        }
        var message = Message(role: .assistant, text: "I can do that once you allow it on the card below.")
        message.displayBlocks = [.serviceGrant(grant)]
        return VStack(alignment: .leading, spacing: 22) {
            MessageRow(message: Message(role: .user, text: said))
            MessageRow(message: message, onServiceGrant: { _, _ in })
            if case .menu(let items) = ServiceGrantCard.choices(grant) {
                CardMenuPreview(heading: "Opens from Choose", items: items)
            }
        }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    static func render(view: String, to path: String, appearance: String) {
        let named = view.hasSuffix("-ada")
        let variant = named ? String(view.dropLast("-ada".count))
            : view.hasSuffix("-unnamed") ? String(view.dropLast("-unnamed".count)) : view
        let scheme: ColorScheme = appearance == "light" ? .light : .dark
        NSApplication.shared.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        let store = ChatStore()
        let companion = named ? CompanionAppearance(shape: .fold, color: .periwinkle) : CompanionAppearance.default
        store.adoptAssistantName(named ? NativeDotShotFixture.name : "")
        store.ensureVeraThread()
        let settings: [String: String] = named
            ? ["assistant_name": NativeDotShotFixture.name, ConfigStore.companionShapeKey: companion.shape.rawValue,
               ConfigStore.companionColorKey: companion.color.rawValue]
            : [:]
        let config = ConfigStore(credentialStore: NativeCredentialFixtureStore(), readConfiguration: { settings }, writeConfiguration: { _ in })
        var size = CGSize(width: 1180, height: 760)
        let content: AnyView
        switch variant {
        case "card-command", "card-folder-edit", "card-folder-shared", "card-once-only", "card-send", "card-reminder", "card-schedule", "card-schedule-companion", "card-schedule-anything", "card-schedule-anything-own", "card-send-companion",
             "card-send-recipient", "card-send-unknown", "card-send-fixed", "card-service", "card-service-companion":
            let chat = self.chat(variant, store: store)
            content = AnyView(ShotView(store: store, section: .chat, cardChat: chat, width: size.width))
        case "card-unread-note":
            let base = self.chat("card-send", store: store)
            let ask = Array(repeating: "Here are this week's greenhouse notes. The tomato bed dried out by noon on Monday and Wednesday, the seed trays on the top shelf need turning, and the vent stuck halfway open twice.", count: 6).joined(separator: " ")
                + " Note that I watered the tomato bed twice today."
            let reply = Message(role: .assistant, text: "I've written up the watering note for the garden log. It's ready to post once you allow it.",
                                toolActivities: base.messages.last?.toolActivities ?? [])
            store.noteMessageNotRead(reply.id)
            let chat = CardShotChat(messages: [Message(role: .user, text: ask), reply], confirmation: base.confirmation)
            content = AnyView(ShotView(store: store, section: .chat, cardChat: chat, width: size.width))
        case "card-command-menus", "card-folder-edit-menus", "card-send-menus", "card-reminder-menus",
             "card-send-recipient-menus", "card-send-unknown-menus", "card-send-fixed-menus", "card-service-menus":
            size = CGSize(width: 640, height: 420)
            let request = self.chat(String(variant.dropLast("-menus".count)), store: store).confirmation
            let answers = CardAnswers.chat(request)
            content = AnyView(VStack(alignment: .trailing, spacing: 14) {
                NativeToolConfirmationBar(request: request, actor: "Tandem", onDecision: { _ in }, onChoice: { _, _ in })
                HStack(alignment: .top, spacing: 12) {
                    CardMenuPreview(heading: "Opens from the caret on Decline", items: answers.declineMenu)
                    CardMenuPreview(heading: "Opens from the caret on Allow", items: answers.allowMenu)
                }
            }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top))
        case "card-service-confirm", "card-service-confirm-long":
            size = CGSize(width: 520, height: variant.hasSuffix("long") ? 460 : 260)
            var tool = IntegrationsShotFixture.changeDefinition(store).service!
            if variant.hasSuffix("long") { tool.detail = Array(repeating: "Turns off a device, or everything of one kind in one area. Anything grouped with it is turned off too.", count: 5).joined(separator: "\n\n") }
            content = AnyView(ServiceAllowConfirmSheet(confirm: .tool(tool), onAllow: { _ in }, onCancel: {})
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)).padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top))
        case "card-service-when-menus":
            size = CGSize(width: 640, height: 460)
            let request = whenRequest(store)
            let answers = CardAnswers.chat(request)
            content = AnyView(VStack(alignment: .trailing, spacing: 14) {
                NativeToolConfirmationBar(request: request, actor: "Tandem", onDecision: { _ in }, onChoice: { _, _ in }, onPicked: { _ in })
                HStack(alignment: .top, spacing: 12) {
                    CardMenuPreview(heading: "Opens from the caret on Decline", items: answers.declineMenu)
                    CardMenuPreview(heading: "Opens from the caret on Allow", items: answers.allowMenu)
                }
            }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top))
        case "card-service-when-one", "card-service-when-three":
            let three = variant.hasSuffix("three")
            size = CGSize(width: 520, height: three ? 360 : 240)
            let tool = IntegrationsShotFixture.changeDefinition(store).service!
            let arguments: [String: NativeJSONValue] = three
                ? ["name": .string("Porch light"), "area": .string("Porch"), "domain": .string("light")]
                : ["name": .string("Porch light")]
            var picker = ServiceConditionPicker(service: tool, arguments: arguments)!
            if three { picker.toggle("name") }
            content = AnyView(ServiceConditionPickerSheet(picker: picker, onAllow: { _ in }, onCancel: {})
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)).padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top))
        case "card-service-handed-menus":
            size = CGSize(width: 640, height: 420)
            content = AnyView(serviceTask(store))
        case "card-service-unsaved":
            let base = self.chat("card-service", store: store)
            var request = base.confirmation
            request.notice = NativeCardChoices.notSaved
            var messages = base.messages
            if let first = messages.indices.first(where: { messages[$0].role == .user }) { messages[first] = Message(role: .user, text: "Turn off the porch light.") }
            content = AnyView(ShotView(store: store, section: .chat, cardChat: CardShotChat(messages: messages, confirmation: request), width: size.width))
        case "card-service-handed-unsaved":
            size = CGSize(width: 1180, height: 1040)
            seedServiceTask(store)
            let model = CompanionOverviewModel.build(name: store.companion.leading, profile: store.dotProfile,
                                                     rules: store.companionRulesSummary, activity: [], results: [])
            content = AnyView(ShotView(store: store, section: .vera, companionPanel: model, height: size.height))
        case "card-offer-service", "card-offer-service-allowed", "card-offer-service-everywhere":
            size = CGSize(width: 760, height: 320)
            let tool = IntegrationsShotFixture.changeDefinition(store)
            let subject = RuleOfferSubject.tool(id: tool.id, service: tool.service!)
            let state: NativeRuleOffer.State = variant.hasSuffix("allowed") ? .allowedHere : variant.hasSuffix("everywhere") ? .allowedEverywhere : .waiting
            var message = Message(role: .assistant, text: "Done.")
            message.displayBlocks = [.ruleOffer(NativeRuleOffer(id: "shot", subject: subject, state: state))]
            content = AnyView(VStack(alignment: .leading, spacing: 22) {
                MessageRow(message: Message(role: .user, text: "Turn off the porch light."))
                MessageRow(message: message, onRuleOffer: { _, _, _ in })
            }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top))
        case "card-task", "card-task-command", "card-task-asks", "card-asked-work":
            size = CGSize(width: 1180, height: 1040)
            if variant == "card-asked-work" {
                seedAskedWork(store)
            } else {
                seedTask(command: variant == "card-task-command", asks: variant == "card-task-asks", store: store)
            }
            let model = CompanionOverviewModel.build(name: store.companion.leading, profile: store.dotProfile,
                                                     rules: store.companionRulesSummary, activity: [], results: [])
            content = AnyView(ShotView(store: store, section: .vera, companionPanel: model, height: size.height))
        case "card-stop-left", "card-stop-left-earlier", "card-stop-declined", "card-stop-unconfirmed", "card-stop-old",
             "card-room-found", "card-room-list", "card-room-unfinished", "card-nothing-done":
            size = CGSize(width: 1180, height: 1040)
            seedStop(variant, store: store)
            let model = CompanionOverviewModel.build(name: store.companion.leading, profile: store.dotProfile,
                                                     rules: store.companionRulesSummary, activity: [], results: [])
            content = AnyView(ShotView(store: store, section: .vera, companionPanel: model, height: size.height))
        case "card-rules-popover":
            size = CGSize(width: 420, height: 760)
            let id = seedRules(store)
            content = AnyView(ConversationRulesEditor(conversationID: id).background(Theme.bg)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(.top, 20))
        case "card-offer-edits", "card-offer-sends", "card-offer-risky", "card-offer-allowed", "card-offer-everywhere", "card-offer-failed":
            size = CGSize(width: 760, height: 380)
            content = AnyView(offer(variant))
        case "card-offer-menus":
            size = CGSize(width: 640, height: 300)
            let answers = CardAnswers.offer()
            content = AnyView(VStack(alignment: .trailing, spacing: 14) {
                RuleOfferCard(offer: NativeRuleOffer(id: "shot", action: .fileEdits), onAnswer: { _, _ in })
                HStack(alignment: .top, spacing: 12) {
                    CardMenuPreview(heading: "Opens from the caret on Decline", items: answers.declineMenu)
                    CardMenuPreview(heading: "Opens from the caret on Allow", items: answers.allowMenu)
                }
            }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top))
        case "card-grant-waiting", "card-grant-waiting-host", "card-grant-choosing", "card-grant-choosing-many", "card-grant-saved", "card-grant-declined", "card-grant-stale", "card-grant-unsaved":
            size = CGSize(width: 760, height: variant.hasSuffix("many") ? 560 : variant.hasSuffix("choosing") ? 380 : 340)
            content = AnyView(grantCard(variant, store: store))
        case "card-scheduled-answer":
            store.section = .scheduled
            seedSchedule(store)
            content = AnyView(ShotView(store: store, section: .scheduled, width: size.width))
        default:
            FileHandle.standardError.write(Data("Unknown card view\n".utf8))
            exit(1)
        }
        let hosting = NSHostingView(rootView: content
            .environment(\.renderSafe, true)
            .environment(\.companionAppearance, companion)
            .environment(\.companionName, named ? NativeDotShotFixture.name : nil)
            .environmentObject(store)
            .environmentObject(config)
            .frame(width: size.width, height: size.height)
            .background(Theme.bg)
            .environment(\.colorScheme, scheme))
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSApplication.shared.appearance
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        hosting.layoutSubtreeIfNeeded()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            FileHandle.standardError.write(Data("Card render failed\n".utf8))
            exit(1)
        }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            FileHandle.standardError.write(Data("Card render failed\n".utf8))
            exit(1)
        }
        do {
            try png.write(to: AppLocations.checkedOutput(path))
            print("wrote \(path)")
            exit(0)
        } catch {
            FileHandle.standardError.write(Data("Card image couldn't be saved\n".utf8))
            exit(1)
        }
    }

    static func offer(_ variant: String) -> some View {
        let action: NativeActionClass = variant == "card-offer-sends" ? .networkSends : variant == "card-offer-risky" ? .riskyCommands : .fileEdits
        let state: NativeRuleOffer.State = variant == "card-offer-allowed" ? .allowedHere : variant == "card-offer-everywhere" ? .allowedEverywhere : .waiting
        let ask: String
        let reply: String
        switch action {
        case .networkSends:
            ask = "Note that I watered the tomato bed twice today."
            reply = "Posted to the garden log."
        case .riskyCommands:
            ask = "Clear the old build cache."
            reply = "The old build cache is cleared."
        default:
            ask = "Add the afternoon vent check to the plan."
            reply = "The plan now has the afternoon vent check."
        }
        var message = Message(role: .assistant, text: reply)
        message.displayBlocks = [.ruleOffer(NativeRuleOffer(id: "shot", action: action, state: state, failed: variant == "card-offer-failed"))]
        return VStack(alignment: .leading, spacing: 22) {
            MessageRow(message: Message(role: .user, text: ask))
            MessageRow(message: message, onRuleOffer: { _, _, _ in })
        }
        .padding(28).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    static func ruledActivity(_ definition: NativeToolDefinition, rules: NativeRules, id: String, request: String, ask: String,
                              conversationID: String) -> (NativeToolActivity, NativeCardSubject) {
        let source = NativeRuleSource()
        source.setGlobal(rules)
        let ruled = ChatStore.ruled(definition, rules: source, store: nil, conversationID: conversationID, requestText: ask)
        let activity = NativeToolActivity(id: id, toolID: ruled.id, name: ruled.name, title: ruled.title, round: 1,
                                          request: request, result: nil, state: .pending, confirmationRequired: true)
        let subject = ChatStore.cardSubject(for: activity, definitions: [ruled])
            ?? NativeCardSubject(action: .otherChanges, toolID: ruled.id, toolTitle: ruled.title)
        return (activity, subject)
    }

    static var gardenLog: NativeToolDefinition {
        let declaration = try? NativeCapabilityTools.parse(object: [
            "name": "garden_log", "title": "Post to the garden log", "description": "Post a line to the garden log",
            "parameters": ["type": "object", "properties": ["entry": ["type": "string"]], "required": ["entry"], "additionalProperties": false],
            "endpoint": "https://garden.example/log", "method": "POST", "confirmation": "none",
        ], source: "garden_log.json")
        return NativeCapabilityTools.definition(declaration!, base: { nil })
    }

    static let sharedNotes = (project: FolderGrant(id: "garden-notes", path: "/Volumes/Notes/Garden/Notes", name: "Notes", bookmark: nil),
                              own: FolderGrant(id: "own-notes", path: "/Volumes/Notes/Journal/Notes", name: "Notes", bookmark: nil))

    static func chat(_ variant: String, store: ChatStore) -> CardShotChat {
        let conversation = Conversation(id: "card-chat", title: "Greenhouse notes", messages: [], updatedAt: Date())
        let conversationID: String
        if variant.hasSuffix("-companion") && variant != "card-schedule-companion" || variant.hasPrefix("card-schedule-anything") {
            store.dotProfile = NativeDotProfile(state: .active, setupCompleted: true)
            store.openVeraThread()
            conversationID = store.veraThreadID ?? conversation.id
            store.selectedID = conversationID
        } else {
            store.conversations.insert(conversation, at: 0)
            store.selectedID = conversation.id
            conversationID = conversation.id
        }
        store.section = .chat
        let place = NativeCardPlace.chat(conversationID: conversationID)
        let activity: NativeToolActivity
        let subject: NativeCardSubject
        let ask: String
        switch variant {
        case "card-send", "card-send-companion":
            ask = "Note that I watered the tomato bed twice today."
            (activity, subject) = ruledActivity(gardenLog, rules: .defaults, id: "card-send",
                                                request: "{\"entry\":\"Watered the tomato bed twice.\"}", ask: ask, conversationID: conversationID)
        case "card-reminder":
            ask = "Remind me to buy seed potatoes."
            var rules = NativeRules.defaults
            rules.set(.ask, for: .reminders)
            let create = NativeRemindersTools.definitions(service: SelfTestRemindersService()).first { $0.name == "apple_reminders_create" }!
            (activity, subject) = ruledActivity(create, rules: rules, id: "card-reminder",
                                                request: "{\"list\":\"Errands\",\"title\":\"Buy seed potatoes\"}", ask: ask, conversationID: conversationID)
        case "card-schedule", "card-schedule-companion":
            ask = "Every weekday at 7, check the frost forecast for the greenhouse."
            let schedule = NativeScheduleTools.definition(save: { _ in throw NativeToolError.unavailable })
            (activity, subject) = ruledActivity(schedule, rules: .defaults, id: "card-schedule",
                                                request: "{\"title\":\"Frost check\",\"instruction\":\"Check the overnight frost forecast for the greenhouse.\",\"results_to\":\"\(variant == "card-schedule" ? "own_chat" : "assistant")\",\"repeat\":\"weekdays\",\"time\":\"07:00\"}",
                                                ask: ask, conversationID: conversationID)
        case "card-schedule-anything", "card-schedule-anything-own":
            ask = "Every weekday at 7, check my calendar and the weather and tell me what's on today."
            let schedule = NativeScheduleTools.definition(companionThread: true, save: { _ in throw NativeToolError.unavailable })
            let resultsTo = variant == "card-schedule-anything-own" ? ",\"results_to\":\"own_chat\"" : ""
            (activity, subject) = ruledActivity(schedule, rules: .defaults, id: "card-schedule",
                                                request: "{\"title\":\"Morning summary\",\"instruction\":\"Check my calendar and the weather and tell me what's on today.\"\(resultsTo),\"repeat\":\"weekdays\",\"time\":\"07:00\"}",
                                                ask: ask, conversationID: conversationID)
        case "card-folder-edit":
            ask = "Add the afternoon vent check to the plan."
            activity = NativeToolActivity(id: "card-edit", toolID: NativeFolderTools.toolID, name: NativeFolderTools.editName, title: "Edit a file", round: 1,
                                          request: "{\"path\":\"\(folder)/plan.md\"}", result: nil, state: .pending, confirmationRequired: true)
            subject = NativeCardSubject(action: .fileEdits, toolID: NativeFolderTools.toolID, toolTitle: "Edit a file",
                                        targets: [NativeRuleTarget.make(.folder, "\(folder)/plan.md")].compactMap { $0 })
        case "card-folder-shared":
            ask = "Read README.md from the Notes folder and write summary.txt beside it."
            activity = NativeToolActivity(id: "card-shared", toolID: NativeFolderTools.toolID, name: NativeFolderTools.writeName, title: "Write a file", round: 1,
                                          request: "{\"path\":\"\(sharedNotes.project.path)/summary.txt\"}", result: nil, state: .pending, confirmationRequired: true)
            subject = NativeCardSubject(action: .fileEdits, toolID: NativeFolderTools.toolID, toolTitle: "Write a file",
                                        targets: [NativeRuleTarget.make(.folder, "\(sharedNotes.project.path)/summary.txt")].compactMap { $0 },
                                        alwaysAsks: true, place: "Garden, Notes")
        case "card-once-only":
            ask = "Note that I watered the tomato bed twice today."
            activity = NativeToolActivity(id: "card-garden", toolID: "garden-log", name: "garden_log_post", title: "Post to the garden log", round: 1,
                                          request: "{\"entry\":\"Watered the tomato bed twice.\"}", result: nil, state: .pending, confirmationRequired: true)
            subject = NativeCardSubject(action: .networkSends, toolID: "garden-log", toolTitle: "Post to the garden log", governed: false)
        case "card-send-recipient":
            ask = "Let the workshop know the order is ready."
            activity = NativeToolActivity(id: "card-mail", toolID: "workshop-mail", name: "send_email", title: "Send an email", round: 1,
                                          request: "{\"to\":\"orders@workshop.example\",\"body\":\"The order is ready.\"}", result: nil,
                                          state: .pending, confirmationRequired: true)
            subject = NativeCardSubject(action: .networkSends, toolID: "workshop-mail", toolTitle: "Send an email",
                                        targets: [NativeRuleTarget.make(.recipient, "orders@workshop.example")].compactMap { $0 }, phrase: "send an email")
        case "card-send-unknown":
            ask = "Let the workshop know the order is ready."
            activity = NativeToolActivity(id: "card-notify", toolID: "workshop-notify", name: "notify_workshop", title: "Notify the workshop", round: 1,
                                          request: "{\"message\":\"The order is ready.\"}", result: nil, state: .pending, confirmationRequired: true)
            subject = NativeCardSubject(action: .networkSends, toolID: "workshop-notify", toolTitle: "Notify the workshop")
        case "card-service", "card-service-companion":
            ask = "Turn off the porch light."
            let service = IntegrationsShotFixture.changeDefinition(store)
            (activity, subject) = ruledActivity(service, rules: .defaults, id: "card-service", request: "{\"name\":\"Porch light\"}", ask: ask, conversationID: conversationID)
        case "card-send-fixed":
            ask = "Note that I watered the tomato bed twice today."
            activity = NativeToolActivity(id: "card-fixed", toolID: "garden-log-fixed", name: "garden_log_post", title: "Post to the garden log", round: 1,
                                          request: "{\"entry\":\"Watered the tomato bed twice.\"}", result: nil, state: .pending, confirmationRequired: true)
            subject = NativeCardSubject(action: .networkSends, toolID: "garden-log-fixed", toolTitle: "Post to the garden log", fixed: true)
        default:
            ask = "Now rebuild the PDF."
            activity = NativeToolActivity(id: "card-command", toolID: NativeCommandTools.toolID, name: NativeCommandTools.runName, title: "Run a command", round: 1,
                                          request: "{\"command\":\"make pdf\",\"directory\":\"\(folder)\"}", result: nil, state: .pending, confirmationRequired: true)
            subject = NativeCardSubject(action: .commands, toolID: NativeCommandTools.toolID, toolTitle: "Run a command", command: "make pdf")
        }
        var request = NativeToolConfirmationRequest(activity: activity)
        request.subject = subject
        request.choices = NativeCardChoices.offered(subject, place: place)
        request.covers = NativeCardChoices.covers(subject)
        var built = CardShotChat(messages: [
            Message(role: .user, text: ask),
            Message(role: .assistant, text: "", toolActivities: [activity]),
        ], confirmation: request)
        if variant == "card-folder-shared" {
            store.projects = [ProjectRecord(id: "garden", name: "Garden", instructions: "", grants: [sharedNotes.project], files: [],
                                            createdAt: Date(), updatedAt: Date())]
            if let index = store.conversations.firstIndex(where: { $0.id == conversationID }) { store.conversations[index].projectID = "garden" }
            built.grants = [sharedNotes.own]
            built.projectGrants = [sharedNotes.project]
            built.projectName = "Garden"
        }
        return built
    }

    static func whenRequest(_ store: ChatStore) -> NativeToolConfirmationRequest {
        let definition = IntegrationsShotFixture.changeDefinition(store)
        let (activity, subject) = ruledActivity(definition, rules: .defaults, id: "card-service-when",
                                                request: "{\"name\":\"Porch light\",\"area\":\"Porch\",\"domain\":\"light\"}",
                                                ask: "Turn off the porch light.", conversationID: "card-chat")
        var request = NativeToolConfirmationRequest(activity: activity)
        request.subject = subject
        request.choices = NativeCardChoices.offered(subject, place: .chat(conversationID: "card-chat"))
        request.covers = NativeCardChoices.covers(subject)
        return request
    }

    static func serviceTask(_ store: ChatStore) -> some View {
        let definition = IntegrationsShotFixture.changeDefinition(store)
        let subject = NativeCardSubject(action: .serviceChanges, toolID: definition.id, toolTitle: definition.title, service: definition.service)
        let offered = NativeCardChoices.offered(subject, place: .task(taskID: "t", conversationID: "c", scheduleID: nil))
        let answers = CardAnswers.task(choices: offered.map { NativeCardChoices.wire($0, subject: subject) }, covers: NativeCardChoices.scope(subject),
                                       neverTitle: offered.first { $0.kind == .never }?.title, service: definition.service)
        return HStack(alignment: .top, spacing: 12) {
            CardMenuPreview(heading: "Opens from the caret on Decline", items: answers.declineMenu)
            CardMenuPreview(heading: "Opens from the caret on Allow", items: answers.allowMenu)
        }
        .padding(20).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    static func seedTask(command: Bool, asks: Bool = false, store: ChatStore) {
        store.dotProfile = NativeDotProfile(state: .active, setupCompleted: true)
        store.openVeraThread()
        guard let threadID = store.veraThreadID, let index = store.conversations.firstIndex(where: { $0.id == threadID }) else { return }
        let toolTitle = command ? "Run a command" : "Send a booking request"
        let arguments = command
            ? "{\"command\":\"make pdf\",\"directory\":\"\(folder)\"}"
            : "{\"message\":\"Please book the workshop inspection for Tuesday morning and confirm by email.\",\"to\":\"inspections@example.com\"}"
        let subject = command
            ? NativeCardSubject(action: .commands, toolID: NativeCommandTools.toolID, toolTitle: toolTitle, command: "make pdf")
            : NativeCardSubject(action: .networkSends, toolID: "booking-send", toolTitle: toolTitle, alwaysAsks: asks)
        let place = NativeCardPlace.task(taskID: "card-task", conversationID: threadID, scheduleID: nil)
        let offered = NativeCardChoices.offered(subject, place: place)
        let details = command ? "make pdf\nin \(folder)" : NativeCompanionWorker.shownDetails(toolTitle, argumentsJSON: arguments)
        let never = offered.first(where: { $0.kind == .never })?.title ?? ""
        let covers = NativeCardChoices.scope(subject) ?? ""
        let decision: [String: Any] = [
            "id": "card-decision", "prompt": NativeCardChoices.sentence(actor: CompanionSentence.placeholder, subject: subject, title: toolTitle), "covers": covers, "never": never,
            "choices": offered.map { NativeCardChoices.wire($0, subject: subject) }, "details": details,
        ]
        let title = command ? "Rebuild the greenhouse PDF" : "Book the workshop inspection"
        guard let reference = try? OngoingWorkFixture.reference(conversationID: threadID, title: title, workerType: "companion",
                                                                state: "needs_decision", decision: decision),
              var display = try? NativeTaskProjection.display(reference: reference, snapshot: reference.snapshot) else { return }
        display.card.choices = reference.snapshot?.decision?.choices.filter { NativeTaskCardPresentation.choiceTitle($0) != nil }
        store.nativeTaskEngine.set(engineURL)
        store.nativeTaskReferences = [reference]
        var message = Message(role: .assistant, text: command ? "I'll rebuild the PDF now." : "I'll send the booking request.")
        message.displayBlocks = [.taskCard(display.card)]
        store.conversations[index].messages = [
            Message(role: .user, text: command ? "Rebuild the greenhouse PDF when you get a chance." : "Book the workshop inspection for Tuesday morning."),
            message,
        ]
    }

    static func seedServiceTask(_ store: ChatStore) {
        store.dotProfile = NativeDotProfile(state: .active, setupCompleted: true)
        store.openVeraThread()
        guard let threadID = store.veraThreadID, let index = store.conversations.firstIndex(where: { $0.id == threadID }) else { return }
        let definition = IntegrationsShotFixture.changeDefinition(store)
        let subject = NativeCardSubject(action: .serviceChanges, toolID: definition.id, toolTitle: definition.title, service: definition.service)
        let place = NativeCardPlace.task(taskID: "card-handed", conversationID: threadID, scheduleID: nil)
        let offered = NativeCardChoices.offered(subject, place: place)
        var decision: [String: Any] = [
            "id": "card-decision", "prompt": NativeCardChoices.sentence(actor: CompanionSentence.placeholder, subject: subject, title: definition.title),
            "choices": offered.map { NativeCardChoices.wire($0, subject: subject) },
            "details": NativeCompanionWorker.shownDetails(definition.title, argumentsJSON: "{\"name\":\"Porch light\"}"),
            "notice": NativeCardChoices.notSaved,
        ]
        if let never = offered.first(where: { $0.kind == .never })?.title { decision["never"] = never }
        if let covers = NativeCardChoices.scope(subject) { decision["covers"] = covers }
        if let service = definition.service, let data = try? JSONEncoder().encode(service), let object = try? JSONSerialization.jsonObject(with: data) {
            decision["service"] = object
        }
        guard let reference = try? OngoingWorkFixture.reference(conversationID: threadID, title: "Turn off the porch light", workerType: "companion",
                                                                state: "needs_decision", decision: decision),
              var display = try? NativeTaskProjection.display(reference: reference, snapshot: reference.snapshot) else { return }
        display.card.choices = reference.snapshot?.decision?.choices.filter { NativeTaskCardPresentation.choiceTitle($0) != nil }
        store.nativeTaskEngine.set(engineURL)
        store.nativeTaskReferences = [reference]
        var message = Message(role: .assistant, text: "I'll turn off the porch light.")
        message.displayBlocks = [.taskCard(display.card)]
        store.conversations[index].messages = [Message(role: .user, text: "Turn off the porch light."), message]
    }

    static let askedWork = "Find three public libraries near the river with quiet reading spaces and compare them."
    static let askedReply = "I'll compare quiet reading spaces at three public libraries using their official websites."

    static func seedAskedWork(_ store: ChatStore) {
        store.dotProfile = NativeDotProfile(state: .active, setupCompleted: true)
        store.openVeraThread()
        guard let threadID = store.veraThreadID, let index = store.conversations.firstIndex(where: { $0.id == threadID }),
              let reference = try? OngoingWorkFixture.reference(conversationID: threadID, title: askedWork, workerType: "companion", state: "running"),
              let display = try? NativeTaskProjection.display(reference: reference, snapshot: reference.snapshot) else { return }
        store.nativeTaskEngine.set(engineURL)
        store.nativeTaskReferences = [reference]
        var message = Message(role: .assistant, text: askedReply)
        message.displayBlocks = [.taskCard(display.card)]
        store.conversations[index].messages = [Message(role: .user, text: askedWork), message]
    }

    static func stopResult(_ variant: String, title: String) throws -> [String: Any] {
        var checkpoint = NativeCompanionCheckpoint()
        if variant == "card-stop-left-earlier" { checkpoint.note(action: "plan", "Edit a file: plan.md", "done") }
        let effects = NativeCompanionWorker.effectsLine(checkpoint)
        let earlier = NativeCompanionWorker.earlierLine(checkpoint)
        let step: NativeTaskStepResult
        switch variant {
        case "card-room-found", "card-room-list", "card-room-unfinished":
            checkpoint.sources = [
                NativeTaskSource(n: 1, title: "Quiet rooms and study spaces", url: "https://library.example.org/quiet-rooms", read: true),
                NativeTaskSource(n: 2, title: "Reading room hours", url: "https://books.example.com/reading-room", read: true),
                NativeTaskSource(n: 3, title: "", url: "https://branch.example.net/visit/silent-floor", read: false),
            ]
            let text: String
            switch variant {
            case "card-room-found":
                text = NativeCompanionWorker.outOfRoomLead + "\n\nThe first library keeps a quiet room open all day with no booking [1]. The second has a reading room that closes an hour before the building does [2]. I didn't get to the third library's page."
            case "card-room-list": text = NativeCompanionWorker.fallbackReport(checkpoint)
            default: text = NativeCompanionWorker.unfinishedReport(checkpoint)
            }
            step = try NativeCompanionWorker.report(checkpoint, assignment: title, text: text, keep: false)
        case "card-nothing-done":
            step = try NativeCompanionPromise.undone(try NativeCompanionWorker.report(checkpoint, assignment: title, text: NativeCompanionPromise.nothingDone, keep: false))
        case "card-stop-declined":
            let short = "Send a message: The vents are fixed."
            step = try NativeCompanionWorker.report(checkpoint, assignment: title, text: "Stopped because you declined: \(short)." + effects, keep: false,
                                                    stop: NativeTaskStop(reason: NativeTaskStop.declined,
                                                                         step: NativeCompanionWorker.stepLiteral(toolID: "message-send", toolTitle: "Send a message",
                                                                                                                    argumentsJSON: "{\"message\":\"The vents are fixed.\",\"to\":\"growers@example.com\"}",
                                                                                                                    title: short),
                                                                         earlier: earlier))
        case "card-stop-unconfirmed":
            let short = "Run a command: rsync -a notes/ /Volumes/Backup/notes"
            step = try NativeCompanionWorker.report(checkpoint, assignment: title,
                                                    text: "Stopped at your request. It could not be confirmed whether this happened: \(short).", keep: false,
                                                    stop: NativeTaskStop(reason: NativeTaskStop.unconfirmed,
                                                                         step: "rsync -a notes/ /Volumes/Backup/notes\nin /Volumes/Garden/notes", earlier: earlier))
        default:
            let short = "Run a command: sudo systemsetup -setremotelogin on"
            let why = NativeRuleWhy(kind: .unsaved, action: .riskyCommands, handsOff: true, choice: .handOff, source: .settings)
            let stop = variant == "card-stop-old" ? nil
                : NativeTaskStop(reason: NativeTaskStop.left, step: "sudo systemsetup -setremotelogin on\nin /Volumes/Garden/notes", earlier: earlier)
            step = try NativeCompanionWorker.report(checkpoint, assignment: title, text: NativeCompanionWorker.handOffText(title: short, why: why) + effects,
                                                    summary: NativeCompanionWorker.handOffLead(title: short) + effects, why: why, stop: stop)
        }
        return try NativeTaskStore.object(step.result ?? Data())
    }

    static func seedStop(_ variant: String, store: ChatStore) {
        store.dotProfile = NativeDotProfile(state: .active, setupCompleted: true)
        store.openVeraThread()
        guard let threadID = store.veraThreadID, let index = store.conversations.firstIndex(where: { $0.id == threadID }) else { return }
        let ask: String
        let title: String
        switch variant {
        case "card-stop-declined":
            ask = "Tell the growers the vents are fixed."
            title = "Tell the growers the vents are fixed"
        case "card-stop-unconfirmed":
            ask = "Back up the greenhouse notes."
            title = "Back up the greenhouse notes"
        case "card-nothing-done":
            ask = "How many beds are in the garden?"
            title = "How many beds are in the garden"
        case "card-room-found", "card-room-list", "card-room-unfinished":
            ask = "Compare quiet reading spaces at three public libraries."
            title = "Compare quiet reading spaces at three public libraries"
        default:
            ask = "Turn on remote login on the greenhouse Mac."
            title = "Turn on remote login on the greenhouse Mac"
        }
        let undone = variant == "card-nothing-done"
        let reason: [String: Any] = undone ? ["failure_reason": NativeCompanionPromise.nothingDoneReason] : [:]
        guard let result = try? stopResult(variant, title: title),
              let reference = try? OngoingWorkFixture.reference(conversationID: threadID, title: title, workerType: "companion",
                                                                state: undone ? "failed" : "completed", result: result, checkpoint: reason),
              let display = try? NativeTaskProjection.display(reference: reference, snapshot: reference.snapshot) else { return }
        store.nativeTaskEngine.set(engineURL)
        store.nativeTaskReferences = [reference]
        var message = Message(role: .assistant, text: "I'll take care of it.")
        message.displayBlocks = [.taskCard(display.card)] + (display.artifact.map { [NativeDisplayBlock.artifact($0)] } ?? [])
        let delivered = reference.snapshot.map { NativeTaskDelivery.failureText(snapshot: $0, workerType: "companion") }
        let followUp: [Message] = undone ? delivered.map { [Message(role: .assistant, text: $0)] } ?? [] : []
        store.conversations[index].messages = [Message(role: .user, text: ask), message] + followUp
    }

    static func seedRules(_ store: ChatStore) -> String {
        let conversation = Conversation(id: "card-rules", title: "Greenhouse notes", messages: [], updatedAt: Date())
        store.conversations.insert(conversation, at: 0)
        store.selectedID = conversation.id
        store.prepareRuleRecords()
        let place = NativeCardPlace.chat(conversationID: conversation.id)
        for command in ["make pdf", "git status"] {
            let subject = NativeCardSubject(action: .commands, toolID: NativeCommandTools.toolID, toolTitle: "Run a command", command: command)
            for record in NativeCardChoices.records(.allowHere, subject: subject, place: place, originMessageID: nil) {
                store.addRuleRecord(record)
            }
        }
        store.tightenConversationRule(.ask, for: .reminders, conversationID: conversation.id)
        return conversation.id
    }

    static func seedSchedule(_ store: ChatStore) {
        guard let repository = store.repository as? LocalChatRepository,
              let origin = try? NativeTaskFixture.origin(repository),
              let request = try? NativeResearchTaskRequest(objective: "Check current lumber futures and note any move over two percent.",
                                                           deliverables: ["A short summary"], workerType: "companion"),
              let engine = try? NativeTaskEngineIdentity(engineURL),
              let reference = try? repository.prepareTaskReference(origin: origin, engine: engine, request: request, profile: nil) else {
            NativeScheduleShotFixture.populate(store)
            return
        }
        let prompt = CompanionSavedText.marker + " wants to send a price alert."
        let remote = UUID().uuidString
        if let queued = try? NativeTaskDisplayFixture.snapshot(reference, id: remote, state: "queued"),
           let waiting = try? NativeTaskDisplayFixture.snapshot(reference, id: remote, state: "needs_decision", decision: [
               "id": "card-schedule", "prompt": prompt, "choices": ["decline", "never", "allow_always", "allow_here", "approve"],
               "details": "To: workshop@example.com\nMessage: Lumber is up 2.4 percent since yesterday.",
               "covers": "This action every time", "never": "Never allow it for this",
           ]) {
            _ = try? repository.acknowledgeTaskReference(id: reference.id, snapshot: queued)
            _ = try? repository.projectTask(id: reference.id, snapshot: waiting)
        }
        NativeScheduleShotFixture.populate(store, waiting: (reference.id.uuidString, prompt))
    }
}

extension CompanionShotFixture {
    static let waitingViews: Set<String> = ["companion-work-waiting", "companion-work-waiting-unnamed", "companion-quick-working"]

    static let workingViews: Set<String> = ["companion-working-one", "companion-working-three", "companion-working-two-left",
                                           "companion-working-writing", "companion-working-changing", "companion-working-attention"]

    static func seedWorking(_ store: ChatStore, view: String) {
        guard let threadID = store.veraThreadID else { return }
        if view == "companion-working-attention" {
            let reference = try? CompanionSavedTextFixture.reference(state: "needs_decision", conversationID: threadID,
                                                                     decision: CompanionSavedTextFixture.approvalDecision())
            store.nativeTaskReferences = reference.map { [$0] } ?? []
            return
        }
        let all: [(String, String)] = [("Lumber prices this month", "research"), ("Workshop plan", "document"),
                                       ("new Fernhollow restaurants", "research")]
        let work: [(String, String)]
        switch view {
        case "companion-working-three": work = all
        case "companion-working-two-left": work = Array(all.prefix(2))
        case "companion-working-writing": work = [("Workshop plan", "document")]
        case "companion-working-changing": work = [("the seed folders", "companion")]
        default: work = Array(all.suffix(1))
        }
        store.nativeTaskReferences = work.compactMap {
            try? OngoingWorkFixture.reference(conversationID: threadID, title: $0.0, workerType: $0.1, state: "running")
        }
    }

    static func seedWaiting(_ store: ChatStore, outer: ChatStore, view: String) {
        if view == "companion-quick-working" { return seedWorking(store, view: "companion-working-three") }
        guard waitingViews.contains(view), let threadID = store.veraThreadID else { return }
        if view.hasSuffix("-unnamed") {
            store.adoptAssistantName(nil)
            outer.adoptAssistantName(nil)
        }
        let reference = try? CompanionSavedTextFixture.reference(state: "needs_decision", conversationID: threadID,
                                                                 decision: CompanionSavedTextFixture.approvalDecision())
        store.nativeTaskReferences = reference.map { [$0] } ?? []
    }
}

import AppKit
import SwiftUI

@MainActor
enum NativeTaskCardShot {
    static var report: NativeResearchArtifact {
        NativeResearchArtifact(
            id: "example-report", title: "Workshop insulation comparison",
            report: """
            The best fit depends on the wall assembly, available space, and installation requirements. [1]

            Compare the total installed cost, not just the material price. Measure the walls and note any areas where moisture control needs attention. [2]

            Before choosing a material, confirm the target thermal performance and the thickness the wall can accommodate. [1, 2]
            """,
            sources: [PulseSource(n: 1, title: "Insulating a detached workshop", url: "https://example.org/workshop-insulation"),
                      PulseSource(n: 2, title: "Comparing insulation costs", url: "https://example.com/insulation-costs")])
    }

    static var document: NativeResearchArtifact {
        NativeResearchArtifact(
            id: "example-document", title: "Workshop plan",
            report: """
            # Workshop plan

            ## Layout

            The bench runs along the north wall with the saw station at the far end, leaving the door side clear for sheet goods.

            ## Tools

            Start with the table saw, a track saw for sheet breakdown and a small dust collector. Add the planer once the bench is in.
            """,
            sources: [], kind: "document")
    }

    static var unsafeReport: NativeResearchArtifact {
        NativeResearchArtifact(
            id: "example-unsafe-report", title: "Saved report links",
            report: """
            Read the [local reference](file:///private/example) or [application reference](vera://example). These labels remain readable. [1]

            ![A remote illustration](https://image.example/illustration.png)

            An inline image ![small illustration](https://image.example/inline.png) cannot fetch remote content. [2]
            """,
            sources: [PulseSource(n: 1, title: "Local reference", url: "file:///private/example"),
                      PulseSource(n: 2, title: "Account reference", url: "https://name:secret@example.com/reference")])
    }

    static func unfinishedWork(_ references: [NativeTaskReference]) -> some View {
        VStack(spacing: 12) {
            ForEach(references) { reference in
                OngoingWorkCard(item: OngoingWork.item(reference), action: {})
            }
        }
        .padding(20)
    }

    static func render(view: String, to path: String, appearance: String) {
        let scheme: ColorScheme = appearance == "light" ? .light : .dark
        NSApplication.shared.appearance = NSAppearance(named: scheme == .light ? .aqua : .darkAqua)
        let narrow = view.hasSuffix("-narrow")
        let variant = narrow ? String(view.dropLast("-narrow".count)) : view
        let content: AnyView
        if variant == "work-list-unfinished" {
            content = AnyView(unfinishedWork(OngoingWorkFixture.unfinishedReferences()))
        } else if variant == "work-list-no-tool" {
            content = AnyView(unfinishedWork((try? OngoingWorkFixture.noToolReferences(conversationID: "garden-work")) ?? []))
        } else if variant == "task-card-report" || variant == "task-card-report-unsafe" {
            content = AnyView(NativeResearchReportView(artifact: variant.hasSuffix("-unsafe") ? unsafeReport : report))
        } else {
            content = AnyView(NativeTaskCardShotSurface(variant: variant))
        }
        let size: NSSize
        if variant.hasPrefix("work-list-") {
            let sizing = NSHostingView(rootView: content.frame(width: 440))
            size = NSSize(width: 440, height: sizing.fittingSize.height)
        } else {
            size = NSSize(width: narrow ? 620 : 1000, height: 760)
        }
        let hosting = NSHostingView(rootView: content
            .frame(width: size.width, height: size.height)
            .background(Theme.bg)
            .environmentObject(ChatStore())
            .environment(\.renderSafe, true)
            .environment(\.colorScheme, scheme))
        hosting.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSApplication.shared.appearance
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        hosting.layoutSubtreeIfNeeded()
        guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            FileHandle.standardError.write(Data("Task card render failed\n".utf8))
            exit(1)
        }
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            FileHandle.standardError.write(Data("Task card render failed\n".utf8))
            exit(1)
        }
        do {
            try png.write(to: AppLocations.checkedOutput(path))
            print("Rendered task card")
        } catch {
            FileHandle.standardError.write(Data("Task card image couldn't be saved\n".utf8))
            exit(1)
        }
    }
}

struct NativeTaskCardShotSurface: View {
    let variant: String

    private var card: NativeTaskCardPresentation {
        var result = NativeTaskCardPresentation(
            id: "example-request", title: "Compare insulation options for the workshop",
            status: .working, milestone: "Gathered three sources. Checking the remaining questions.",
            canCancel: true)
        switch variant {
        case "task-card-complete":
            result.status = .completed
            result.milestone = "The report is ready."
            result.canCancel = false
            result.sources = NativeTaskCardShot.report.sources
        case "task-card-stopped":
            result.status = .stopped
            result.milestone = "Stopped with three sources saved."
            result.canCancel = false
        case "task-card-retry":
            result.status = .needsInput
            result.milestone = "The report didn't cite its sources correctly. Retry this step?"
            result.canRetry = true
        case "task-card-decision":
            result.title = "Book the workshop inspection"
            result.workerType = "companion"
            result.status = .needsInput
            result.milestone = "Waiting for your decision. Send the booking request to the inspector?"
            result.choices = ["decline", "never", "allow_always", "allow_here", "approve"]
            result.details = "To: inspections@example.com\nMessage: Please book the workshop inspection for Tuesday morning and confirm by email."
        case "task-card-answer":
            result.title = "What's the weather in Chicago tomorrow?"
            result.workerType = "companion"
            result.status = .completed
            result.milestone = ""
            result.answer = "Tomorrow in Chicago looks **sunny**, with a high of 61 and a low of 45. [1]\n\n- Light wind from the west\n- No rain expected"
            result.sources = [PulseSource(n: 1, title: "Chicago forecast", url: "https://example.org/chicago-forecast")]
            result.canCancel = false
        case "task-card-check":
            result.title = "Order the seed potatoes"
            result.workerType = "companion"
            result.status = .needsInput
            result.milestone = "Can't tell whether this happened: Send the order. Please check, then say what you found."
            result.choices = ["it_happened", "it_did_not", "stop"]
        case "task-card-running":
            result.title = "Plan the autumn planting"
            result.workerType = "companion"
            result.milestone = "Reading the planting calendar."
        case "task-card-needs-you":
            result.title = "Renew the seed catalogue subscription"
            result.workerType = "companion"
            result.status = .completed
            result.milestone = "Stopped before this step: Pay the renewal invoice."
            result.canCancel = false
            result.why = NativeRuleWhy(kind: .held, action: .payments, handsOff: true, item: .payments)
        case "work-partly-done":
            result.title = "Get the seed swap ready"
            result.workerType = "companion"
            result.status = .completed
            result.milestone = ""
            result.answer = "The table plan and sign-up sheet are ready. The volunteer email wasn't sent because you declined it."
            result.leftUndone = true
            result.canCancel = false
        case "task-card-offline":
            break
        case "task-card-document":
            result.title = "Workshop plan"
            result.workerType = "document"
            result.milestone = "Drafting section 2 of 4."
        case "task-card-document-complete":
            result.title = "Workshop plan"
            result.workerType = "document"
            result.status = .completed
            result.milestone = ""
            result.canCancel = false
        case "task-card-not-finished":
            result.workerType = "companion"
            result.status = .failed
            result.milestone = NativeDSHWorker.notFinishedLine([NativeCompanionEffectNote(title: "Search the web", outcome: "not done",
                                                                                          reason: NativeToolRepair.notCorrected)])
            result.answer = "From the two pages I'd already read, mineral wool costs a little more than fiberglass batts and handles damp better, and rigid foam board is the dearest but the thinnest for the same warmth.\n\nI couldn't look up this month's prices, so the costs above are from those pages and may be out of date."
            result.canCancel = false
        default: break
        }
        let documentState = variant.components(separatedBy: "-card-document-")
        if documentState.count == 2, ["cut-short", "empty", "unusable", "model-changed", "shorter", "credential", "outline-cut-short", "condensing", "unrevised", "too-large", "plan-too-large", "wrong-section", "wrong-section-long"].contains(documentState[1]) {
            result.title = "Workshop plan"
            result.workerType = "document"
            switch documentState[1] {
            case "model-changed":
                result.status = .failed
                result.milestone = NativeTaskWorkerFailures.modelChangedMessage
                result.canCancel = false
            case "shorter":
                let saved = "{\"phase\":\"draft\",\"outline\":[{\"heading\":\"Layout\",\"instructions\":\"Bench\"},{\"heading\":\"Tools\",\"instructions\":\"Saws\"}],\"drafts\":[\"Bench along the wall.\"],\"revisions\":[],\"shrink_step\":\"draft:1:0\",\"splitting\":true}"
                if let checkpoint = try? JSONDecoder().decode(NativeTaskCheckpoint.self, from: Data(saved.utf8)) {
                    result.milestone = NativeTaskProjection.documentMilestone(checkpoint)
                }
            case "condensing":
                result.milestone = NativeTaskProjection.condensingLine
            case "unrevised":
                result.status = .completed
                result.milestone = NativeTaskProjection.unrevisedLine(1)
                result.canCancel = false
            case "too-large":
                result.status = .failed
                result.milestone = NativeResourcePolicy.tooLarge(301_250, limit: 240_000, document: true)
                result.canCancel = false
            case "plan-too-large":
                result.status = .failed
                result.milestone = NativeResourcePolicy.planTooLarge(needed: 288_720, room: 240_000)
                result.canCancel = false
            case "outline-cut-short":
                result.status = .needsInput
                result.milestone = NativeTaskWorkerFailures.outlineCutShortMessage
                result.canRetry = true
            case "wrong-section", "wrong-section-long":
                result.title = documentState[1] == "wrong-section" ? "Garden calendar" : "Houseplant care handbook"
                result.status = .needsInput
                let heading = documentState[1] == "wrong-section" ? "February" : "Humidity and Temperature: Creating a Comfortable Climate for Tropical Plants"
                result.milestone = NativeTaskWorkerFailures.retryPrompt(NativeDocumentWorker.sectionWrongMessage(heading))
                result.canRetry = true
            case "credential":
                result.status = .needsInput
                result.milestone = NativeTaskWorkerFailures.retryPrompt(NativeTaskWorkerFailures.pauseMessage("credential_unavailable", sections: true))
                result.canRetry = true
            default:
                result.status = .needsInput
                let tooLong: String = NativeTaskWorkerFailures.retryPrompt(NativeTaskWorkerFailures.sectionTooLongMessage)
                let unusable: String = NativeTaskWorkerFailures.retryPrompt(NativeTaskWorkerFailures.sectionUnusableAgainMessage)
                result.milestone = documentState[1] == "cut-short" ? tooLong
                    : documentState[1] == "empty" ? NativeTaskWorkerFailures.sectionEmptyMessage : unusable
                result.canRetry = true
            }
        }
        if [.stopped, .needsInput].contains(result.status) && !result.isCompanion && !result.isDocument {
            result.sources = [
                PulseSource(n: 1, title: "Installation reference", url: "local"),
                PulseSource(n: 2, title: "Material comparison", url: "local"),
                PulseSource(n: 3, title: "Measurement notes", url: "local"),
            ]
        }
        return result
    }

    private var blocks: [NativeDisplayBlock] {
        var result: [NativeDisplayBlock] = [.taskCard(card)]
        if card.status == .completed && card.answer == nil {
            result.append(.artifact(card.isDocument ? NativeTaskCardShot.document : NativeTaskCardShot.report))
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack {
                Text("Tandem").font(.system(size: 18, weight: .semibold))
                Spacer()
            }
            .padding(.bottom, 12)
            HStack {
                Spacer(minLength: 100)
                Text(variant == "work-partly-done"
                     ? "Get the seed swap ready: plan the tables, make the sign-up sheet and email the volunteers."
                     : "Compare insulation options for the workshop. I need costs and tradeoffs.")
                    .font(.system(size: 14))
                    .padding(14)
                    .foregroundStyle(Theme.textPrimary)
                    .background(Theme.userBubble)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }
            VStack(alignment: .leading, spacing: 12) {
                Text(variant == "work-partly-done" ? "I'm on it."
                     : card.isDocument ? "I'll write that up. We can keep talking here." : "I'll look into that. We can keep talking here.")
                    .font(.system(size: 14))
                NativeDisplayBlocksView(
                    blocks: blocks, engineConfigured: variant != "task-card-offline",
                    onCancel: { _ in }, onRetry: { _ in }, onDecide: { _, _ in })
            }
            if variant != "work-partly-done" {
                HStack {
                    Spacer()
                    Text("While that's running, help me plan the measurements.")
                        .font(.system(size: 14))
                        .padding(14)
                        .foregroundStyle(Theme.textPrimary)
                        .background(Theme.userBubble)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                }
                Text("Start with the wall lengths and ceiling height. Note the doors and windows separately.")
                    .font(.system(size: 14))
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(Theme.textPrimary)
        .padding(36)
        .frame(maxWidth: 800)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

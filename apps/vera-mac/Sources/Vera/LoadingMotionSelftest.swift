import AppKit
import SwiftUI

enum LoadingMotionEvent: CaseIterable {
    case appear
    case remove
    case show
    case hide
    case minimize
    case restore
    case reduceOn
    case reduceOff

    func apply(to gate: inout LoadingMotionGate) {
        switch self {
        case .appear: gate.appeared = true
        case .remove: gate.appeared = false
        case .show, .restore: gate.hostVisible = true
        case .hide, .minimize: gate.hostVisible = false
        case .reduceOn: gate.reduceMotion = true
        case .reduceOff: gate.reduceMotion = false
        }
    }
}

@MainActor
extension SelfTest {
    static func runLoadingMotion() throws {
        let require = NativeTaskFixture.require
        try loadingMotionPolicy(require)
        try loadingMotionGate(require)
        try loadingMotionChurn(require)
        try loadingMotionImageTime(require)
        try loadingMotionImageProgress(require)
        try loadingMotionImageSize(require)
    }

    private static func loadingMotionPolicy(_ require: (Bool, String) throws -> Void) throws {
        try require(LoadingMotion.runs(reduceMotion: false, visible: true), "A visible placeholder moves when motion is allowed")
        try require(!LoadingMotion.runs(reduceMotion: true, visible: true), "Reduce Motion keeps a visible placeholder still")
        try require(!LoadingMotion.runs(reduceMotion: false, visible: false), "A placeholder nobody can see stays still")
        try require(!LoadingMotion.runs(reduceMotion: true, visible: false), "A hidden placeholder stays still under Reduce Motion")
    }

    private static func loadingMotionStep(_ gate: inout LoadingMotionGate, _ event: LoadingMotionEvent) -> LoadingMotionGate.Change {
        event.apply(to: &gate)
        return gate.settle()
    }

    private static func loadingMotionGate(_ require: (Bool, String) throws -> Void) throws {
        var gate = LoadingMotionGate()
        try require(gate.settle() == .unchanged && !gate.running, "A fresh placeholder starts still")
        try require(loadingMotionStep(&gate, .appear) == .unchanged, "Appearing before the window reports it visible keeps it still")
        try require(loadingMotionStep(&gate, .show) == .start && gate.running, "Shown and allowed to move, the loop starts once")
        try require(loadingMotionStep(&gate, .show) == .unchanged, "Being reported visible again starts nothing new")
        try require(loadingMotionStep(&gate, .reduceOn) == .stop && !gate.running, "Turning Reduce Motion on stops the loop")
        try require(loadingMotionStep(&gate, .reduceOn) == .unchanged, "Reduce Motion reported twice changes nothing")
        try require(loadingMotionStep(&gate, .reduceOff) == .start && gate.running, "Turning Reduce Motion off resumes one loop")
        try require(loadingMotionStep(&gate, .reduceOff) == .unchanged, "Reduce Motion off reported twice starts nothing new")
        try require(loadingMotionStep(&gate, .hide) == .stop, "A hidden placeholder stops its loop")
        try require(loadingMotionStep(&gate, .show) == .start, "Shown again, it resumes one loop")
        try require(loadingMotionStep(&gate, .minimize) == .stop, "A minimized or covered window stops the loop")
        try require(loadingMotionStep(&gate, .restore) == .start, "Restoring the window resumes one loop")
        try require(loadingMotionStep(&gate, .remove) == .stop && !gate.running, "A removed placeholder stops its loop")
        try require(loadingMotionStep(&gate, .appear) == .start, "Put back on screen, it resumes one loop")

        var reduced = LoadingMotionGate()
        _ = loadingMotionStep(&reduced, .reduceOn)
        _ = loadingMotionStep(&reduced, .appear)
        try require(loadingMotionStep(&reduced, .show) == .unchanged && !reduced.running, "Under Reduce Motion a visible placeholder never starts")
        try require(loadingMotionStep(&reduced, .reduceOff) == .start, "Allowing motion while visible starts the loop live")
    }

    private static func loadingMotionChurn(_ require: (Bool, String) throws -> Void) throws {
        var gate = LoadingMotionGate()
        var drivers = 0
        var seed: UInt64 = 0x2545F4914F6CDD1D
        let events = LoadingMotionEvent.allCases
        for _ in 0..<4000 {
            seed ^= seed << 13
            seed ^= seed >> 7
            seed ^= seed << 17
            let event = events[Int(seed % UInt64(events.count))]
            switch loadingMotionStep(&gate, event) {
            case .start:
                try require(drivers == 0, "A loop never starts while another is running")
                drivers += 1
            case .stop:
                try require(drivers == 1, "A loop only stops when one is running")
                drivers -= 1
            case .unchanged:
                break
            }
            try require(drivers == (gate.running ? 1 : 0), "The running flag matches the number of loops")
            try require(gate.running == gate.wanted, "After each change the loop matches the policy")
            try require(gate.settle() == .unchanged, "Settling twice never starts or stops a second loop")
        }
    }

    private static func loadingMotionImageTime(_ require: (Bool, String) throws -> Void) throws {
        try require(ImageGenerationPlaceholder.fixedTime(frozen: nil, moving: false) == ImageGenerationPlaceholder.restingTime,
                    "A still image placeholder draws at the resting time")
        try require(ImageGenerationPlaceholder.fixedTime(frozen: nil, moving: true) == nil,
                    "A moving image placeholder follows the clock")
        try require(ImageGenerationPlaceholder.fixedTime(frozen: 0.7, moving: true) == 0.7
                    && ImageGenerationPlaceholder.fixedTime(frozen: 0.7, moving: false) == 0.7,
                    "A fixture time always wins so pictures stay the same")
    }

    private static func loadingMotionPixels(_ effect: ImagePlaceholderEffect, time: Double, progress: Double) throws -> [UInt8] {
        let view = Canvas { context, size in
            ImagePlaceholderPainter.draw(effect, in: &context, size: size, time: time, progress: progress)
        }
        .frame(width: 160, height: 160)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        guard let image = renderer.cgImage else { throw NativeTaskFixture.Failure.assertion("The image placeholder draws") }
        let width = image.width
        let height = image.height
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { throw NativeTaskFixture.Failure.assertion("The image placeholder pixels can be read") }
        return buffer
    }

    private static func loadingMotionImageProgress(_ require: (Bool, String) throws -> Void) throws {
        let still = ImageGenerationPlaceholder.restingTime
        for effect in ImagePlaceholderEffect.allCases {
            let early = try loadingMotionPixels(effect, time: still, progress: 0.2)
            let again = try loadingMotionPixels(effect, time: still, progress: 0.2)
            let late = try loadingMotionPixels(effect, time: still, progress: 0.8)
            try require(early == again, "A still \(effect) placeholder draws the same picture for the same progress")
            try require(early != late, "A still \(effect) placeholder still shows progress moving")
        }
    }

    private static func loadingMotionImageSize(_ require: (Bool, String) throws -> Void) throws {
        let activity = NativeToolActivity(
            id: "loading-motion", toolID: NativeImageTools.toolID, name: NativeImageTools.toolName,
            title: NativeImageTools.title, round: 1, request: "{\"prompt\":\"a cabin in the snow\",\"size\":\"1024x1024\"}",
            result: nil, state: .pending, confirmationRequired: false,
            progress: NativeToolProgress(completed: 12, total: 40, label: "Step 12 of 40"))
        for effect in ImagePlaceholderEffect.allCases {
            let still = NSHostingView(rootView: AnyView(ImageGenerationPlaceholder(activity: activity, onCancel: {}, effectOverride: effect)
                .environment(\.renderSafe, true)))
            let fixture = NSHostingView(rootView: AnyView(ImageGenerationPlaceholder(activity: activity, onCancel: {}, effectOverride: effect,
                                                                                    frozenTime: 2.1)
                .environment(\.renderSafe, true)))
            try require(still.fittingSize == fixture.fittingSize, "A still \(effect) placeholder keeps the size of the drawn one")
        }
    }
}

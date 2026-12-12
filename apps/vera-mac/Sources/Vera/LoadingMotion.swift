import SwiftUI

enum LoadingMotion {
    static let pulseResting: Double = 0.9
    static let pulseLow: Double = 0.45

    static func runs(reduceMotion: Bool, visible: Bool) -> Bool {
        !reduceMotion && visible
    }
}

struct LoadingMotionGate: Equatable {
    enum Change: Equatable {
        case start
        case stop
        case unchanged
    }

    var appeared = false
    var hostVisible = false
    var reduceMotion = false
    private(set) var running = false

    var wanted: Bool {
        LoadingMotion.runs(reduceMotion: reduceMotion, visible: appeared && hostVisible)
    }

    mutating func settle() -> Change {
        let target = wanted
        guard target != running else { return .unchanged }
        running = target
        return target ? .start : .stop
    }
}

struct LoadingMotionModifier: ViewModifier {
    @Binding var running: Bool
    var enabled: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.renderSafe) private var renderSafe
    @State private var gate = LoadingMotionGate()

    func body(content: Content) -> some View {
        content
            .background {
                if enabled && !renderSafe {
                    TandemHostVisibilityProbe { visible in
                        DispatchQueue.main.async {
                            gate.hostVisible = visible
                            settle()
                        }
                    }
                }
            }
            .onAppear {
                gate.appeared = true
                gate.reduceMotion = reduceMotion
                settle()
            }
            .onDisappear {
                gate.appeared = false
                settle()
            }
            .onChange(of: reduceMotion) { _, value in
                gate.reduceMotion = value
                settle()
            }
    }

    private func settle() {
        guard gate.settle() != .unchanged else { return }
        running = gate.running
    }
}

extension View {
    func loadingMotion(_ running: Binding<Bool>, enabled: Bool = true) -> some View {
        modifier(LoadingMotionModifier(running: running, enabled: enabled))
    }
}

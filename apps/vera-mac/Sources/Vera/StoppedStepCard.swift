import SwiftUI

enum StoppedStepCopy {
    static let leftRest = " did not run this step. It's left to you."
    static let notAllowedRest = " did not run this step. It's not allowed."
    static let declined = "You declined this step. It was not run."
    static let unconfirmed = "You stopped this work. Check whether this step happened."
    static let stepLabel = "Step: "

    static func line(_ reason: String, why: NativeRuleWhy? = nil) -> CompanionLine {
        switch reason {
        case NativeTaskStop.declined: return .literal(declined)
        case NativeTaskStop.unconfirmed: return .literal(unconfirmed)
        default: return .parts([.name, .text(rest(why))])
        }
    }

    static func rest(_ why: NativeRuleWhy?) -> String {
        guard let why, RefusalCopy.label(why) == RefusalCopy.notAllowed else { return leftRest }
        return notAllowedRest
    }

    static func plain(_ stop: NativeTaskStop, why: NativeRuleWhy?, places: RulePlaces, name: String?) -> String {
        var parts = [line(stop.reason, why: why).plain(name: name), stop.step]
        if stop.reason == NativeTaskStop.left, let why { parts.append(RefusalCopy.plain(why, places: places, name: name)) }
        if let earlier = stop.earlier, !earlier.isEmpty { parts.append(earlier) }
        return parts.joined(separator: "\n\n")
    }

    static func strings(name: String?) -> [String] {
        let lines: [String] = [NativeTaskStop.left, NativeTaskStop.declined, NativeTaskStop.unconfirmed].map { line($0).plain(name: name) }
        return lines + [CompanionLine.parts([.name, .text(notAllowedRest)]).plain(name: name), stepLabel]
    }
}

struct StoppedStepView: View {
    let stop: NativeTaskStop
    let why: NativeRuleWhy?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CompanionLineText(line: StoppedStepCopy.line(stop.reason, why: why))
                .font(.system(size: 13))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            let block = Text(verbatim: stop.step)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Theme.textPrimary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(10)
            Group {
                if stop.step.count > 700 || stop.step.split(separator: "\n").count > 10 {
                    ScrollView { block }.frame(height: 220)
                } else {
                    block
                }
            }
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.bg))
            .accessibilityLabel(StoppedStepCopy.stepLabel + stop.step)
            if stop.reason == NativeTaskStop.left, let why {
                RefusalReasonLine(why: why)
            }
            if let earlier = stop.earlier, !earlier.isEmpty {
                Text(verbatim: earlier)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

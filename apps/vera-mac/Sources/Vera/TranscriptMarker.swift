import SwiftUI

enum TranscriptMarker: Equatable, Sendable {
    case preferenceSaved(String)
    case preferenceChanged(String, String)
    case preferenceRemoved(String)
    case preferencesUpdated
    case preferenceRemovedUnnamed

    var text: String {
        switch self {
        case .preferencesUpdated:
            "Preferences updated"
        case .preferenceRemovedUnnamed:
            "Preference removed"
        case .preferenceSaved(let statement):
            "Saved your preference \(NativePreferencePrompt.quoted(statement))."
        case .preferenceChanged(let before, let after):
            "Changed your preference \(NativePreferencePrompt.quoted(before)) to \(NativePreferencePrompt.quoted(after))."
        case .preferenceRemoved(let statement):
            "Removed your preference \(NativePreferencePrompt.quoted(statement))."
        }
    }

    var icon: InterfaceIcon {
        switch self {
        case .preferenceSaved, .preferenceChanged, .preferenceRemoved, .preferencesUpdated, .preferenceRemovedUnnamed: .done
        }
    }
}

struct TranscriptMarkerRow: View {
    let marker: TranscriptMarker

    var body: some View {
        HStack(spacing: 5) {
            InterfaceIconView(icon: marker.icon, size: InterfaceIconSize.small)
            Text(marker.text).multilineTextAlignment(.center)
        }
        .font(.system(size: ConversationMetrics.metaSize))
        .foregroundStyle(Theme.warmTextSecondary)
        .frame(maxWidth: .infinity, alignment: .center)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(marker.text)
    }
}

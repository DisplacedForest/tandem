import Foundation

enum AppSection: String, CaseIterable, Identifiable {
    case vera, chat, projects, artifacts, scheduled, integrations, memory
    var id: String { rawValue }
    var title: String {
        switch self {
        case .vera: "Your companion"; case .chat: "Chats"; case .projects: "Projects"
        case .artifacts: "Library"; case .scheduled: "Scheduled"; case .integrations: "Plugins"
        case .memory: "Memory"
        }
    }
    var icon: String {
        switch self {
        case .vera: "sparkle"
        case .chat: "bubble.left"
        case .projects: "folder"
        case .artifacts: "books.vertical"
        case .scheduled: "calendar.badge.clock"
        case .integrations: "puzzlepiece.extension"
        case .memory: "tray.full"
        }
    }
    var glyph: InterfaceIcon {
        switch self {
        case .vera: .companion
        case .chat: .chat
        case .projects: .projects
        case .artifacts: .library
        case .scheduled: .scheduled
        case .integrations: .plugins
        case .memory: .memory
        }
    }
    var placeholder: (title: String, note: String)? {
        switch self {
        case .projects: ("Projects", "Group a body of work: instructions, folders, files and the conversations that belong together.")
        case .artifacts: ("Library", "Documents, images and file changes made in your chats are collected here.")
        case .scheduled: ("Scheduled", "Work Tandem runs on a schedule, with its upcoming runs and history.")
        case .integrations: ("Plugins", "Services Tandem can use, with what each one is allowed to do.")
        default: nil
        }
    }
}

enum SettingsTab: String, CaseIterable, Identifiable {
    case connection, model, persona, memory, nativeTools, rules, image, search, identity, about
    var id: String { rawValue }
}

/// One numbered source backing a Pulse card (for per-paragraph chips + the expandable list).
struct PulseSource: Identifiable, Hashable, Codable {
    let n: Int
    let title: String
    let url: String
    var id: Int { n }
}

/// One real (retrieved + re-hosted) photo woven into a Pulse card's body.
struct PulseInlineImage: Identifiable, Hashable {
    let n: Int            // matches the body's [[img:n]] token
    let url: String
    let caption: String
    let sourceN: Int?     // numbered source it came from (nil/0 = image search)
    var id: Int { n }
}

/// A confirm-able action a Pulse card carries. Confirming runs it server-side via /actions/commit.
struct PulseAction: Hashable {
    let verb: String        // e.g. "ha.service", "knowledge.set"
    let preview: String     // human-readable description of what will happen
    let risk: String        // "none" | "low" | "medium" | "high"
    let reversible: Bool
    let token: String       // content-hash token to commit/dismiss
}

/// One row of a multi-item digest card (e.g. the weekly "worth adding" media list). Each
/// item carries its own staged action and is independently approve/skip-able.
struct PulseDigestItem: Identifiable, Hashable {
    let itemID: String
    let title: String
    let subtitle: String
    let mediaType: String?   // "movie" | "tv" (media digests)
    let tmdbID: Int?
    let token: String?       // staged action token (for reference; decisions go by item id)
    var state: String        // "pending" | "approved" | "skipped" | "info" (flag-only, no action)
    var poster: String? = nil // poster thumbnail URL
    var link: String? = nil   // IMDb (or TMDB) page
    var group: String? = nil  // source group for update rows (Containers/HACS/Network/…)
    var id: String { itemID }
}

/// One polymorphic snapshot inside a grooming change-set. `kind` selects which fields are
/// meaningful: a vera-memory `belief` (topic/content/tier), a knowledge-store `entity`
/// (type/name/attrs), or a codified `type` (schema fields + the entities it now governs).
struct GroomSnapshot: Hashable {
    var kind: String = "belief"   // belief | entity | type
    let id: String
    // belief
    var topic: String = ""
    var content: String = ""
    var tier: String = "archive"
    // entity
    var type: String = ""
    var name: String = ""
    var attrs: [String: String] = [:]
    // type (knowledge promotion)
    var schemaFields: [String] = []   // required fields of the codified schema
    var entityCount: Int = 0
    var migrated: [String] = []       // names of the entities the schema now governs

    /// One concrete summary line for the row (no blanks, no generic placeholders).
    var line: String {
        switch kind {
        case "entity":
            let a = attrs.isEmpty ? "" : " · " + attrs.map { "\($0.key): \($0.value)" }.sorted().joined(separator: ", ")
            let label = name.isEmpty ? id : name
            return "\(label)\(type.isEmpty ? "" : " (\(type))")\(a)"
        case "type":
            let f = schemaFields.isEmpty ? "" : " · " + schemaFields.joined(separator: ", ")
            return "\(type) · \(entityCount) entit\(entityCount == 1 ? "y" : "ies")\(f)"
        default:
            return topic.isEmpty ? content : "\(topic): \(content)"
        }
    }

    /// Expanded before/after detail (revealed by the row's disclosure).
    var detail: [String] {
        switch kind {
        case "entity":
            return attrs.isEmpty ? ["(no attributes)"] : attrs.map { "\($0.key): \($0.value)" }.sorted()
        case "type":
            return (schemaFields.isEmpty ? [] : ["fields: " + schemaFields.joined(separator: ", ")])
                 + migrated.map { "• \($0)" }
        default:
            return topic.isEmpty ? [content] : ["\(topic): \(content)"]
        }
    }
}

/// One reversible op Vera applied while grooming. `store` routes Restore/Reject to
/// the right backend (vera-memory vs the knowledge store).
struct GroomOp: Identifiable, Hashable {
    let index: Int
    let type: String          // merge | forget | promote | archive | gc | codify
    let store: String         // memory | knowledge
    let reason: String
    let before: [GroomSnapshot] // the pre-change snapshot(s) — what restore brings back
    let after: GroomSnapshot?   // the result (nil for forget/gc)
    var id: Int { index }
    var reversible: Bool { !before.isEmpty }   // undo is offered wherever a before-snapshot exists
}

struct PulseCard: Identifiable, Hashable {
    let id: String
    var title: String      // "Pulse · " prefix stripped
    var preview: String
    var subtitle: String
    var imageURL: String? = nil
    var tint: String? = nil       // "#rrggbb" panel tint from the image's dominant color
    var sources: [String] = []    // source URLs (for favicon row) — derived from sourceList
    var sourceList: [PulseSource] = []        // numbered sources (chips + expandable list)
    var inlineImages: [PulseInlineImage] = []  // real photos placed via [[img:n]] tokens
    var body: String = ""         // full markdown body (markers stripped) for the expanded view
    var status: String? = nil     // vera-api lifecycle: new|seen|bookmarked|promoted
    var kind: String = "research" // research feed vs an ambient vein
    var severity: String? = nil   // ambient severity — notice|alert|critical (nil = neutral)
    var action: PulseAction? = nil // a confirm-able action this card proposes
    var provenance: String = "scheduled"
    var read: Bool = false        // has this person opened this card's detail?
    var category: String? = nil
    var changeSet: [GroomOp] = [] // reversible memory-tending diff (audit + restore)
    var items: [PulseDigestItem] = [] // multi-item digest rows (per-row approve/skip)
}

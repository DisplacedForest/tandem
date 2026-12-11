import Foundation

@MainActor
extension SelfTest {
    static func runSidebarDestinations() throws {
        let require = NativeTaskFixture.require
        let primary = SidebarDestination.primary
        let secondary = SidebarDestination.secondary
        try require(primary == [.chats, .library, .scheduled, .integrations], "The global rail lists Home, Library, Scheduled and Plugins")
        try require(secondary == [.projects, .memory], "The More menu lists Projects and Memory")
        try require(!SidebarDestination.allCases.map(\.title).contains { ["Pulse", "Workflows", "Activity"].contains($0) },
                    "Pulse, Workflows and Activity are no longer destinations")
        try require(Set(primary).isDisjoint(with: secondary), "No destination appears in both the rail and the More menu")
        try require(Set(primary).union(secondary) == Set(SidebarDestination.allCases) && primary.count + secondary.count == SidebarDestination.allCases.count, "Every destination is reachable exactly once")

        let panes: [AgenticPane] = [.canvas, .activity]
        let reachable = AppSection.allCases.filter { $0 != .pulse && $0 != .agentic }
        for section in [AppSection.pulse, .agentic] {
            try require(SidebarDestination.allCases.allSatisfy { !$0.isSelected(section: section, pane: .canvas) && !$0.isSelected(section: section, pane: .activity) },
                        "No sidebar destination leads to \(section.rawValue)")
        }
        for section in reachable {
            for pane in panes {
                try require(SidebarDestination.library.isSelected(section: section, pane: pane) == (section == .artifacts), "Library is selected only for the library section")
                try require(SidebarDestination.chats.isSelected(section: section, pane: pane) == (section == .chat), "Chats is selected only for the chats section")
                let selected = SidebarDestination.allCases.filter { $0.isSelected(section: section, pane: pane) }.count + (section == .vera ? 1 : 0)
                try require(selected == 1, "Exactly one sidebar row is selected for \(section.rawValue) with the \(pane.rawValue) pane")
            }
        }

        try require(!SidebarDestination.chats.isSelected(section: .chat, pane: .canvas, showingConversation: true), "Chats steps aside while a listed conversation row is selected")
        for section in reachable {
            let shown = SidebarDestination.allCases.filter { $0.isSelected(section: section, pane: .canvas, showingConversation: true) }.count
                + (section == .vera ? 1 : 0) + (section == .chat ? 1 : 0)
            try require(shown == 1, "Exactly one sidebar row is selected for \(section.rawValue) while a conversation row is shown")
        }
        try require(SidebarDestination.allCases.allSatisfy { !$0.title.isEmpty && $0.glyph.image != nil }, "Every destination has a title and an icon")
        for section in [AppSection.chat, .vera, .projects] {
            try require(SidebarDestination.primary.filter { $0.isRailSelected(section: section, pane: .canvas) } == [.chats],
                        "Home stays selected through ordinary, companion and project navigation")
        }
        try require(AppSection.artifacts.title == "Library", "The artifacts section is called Library")
    }
}

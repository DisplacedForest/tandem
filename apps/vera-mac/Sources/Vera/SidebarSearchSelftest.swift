import Foundation

enum SidebarSearchSelftest {
    static func require(_ value: Bool, _ message: String) throws {
        if !value { throw NativeTaskFixture.Failure.assertion("Sidebar search: " + message) }
    }

    static func run() throws {
        try require(SidebarSearch.showsProjects(query: "", projects: 0) && SidebarSearch.showsProjects(query: "   ", projects: 0)
                    && !SidebarSearch.nothingMatched(query: "", projects: 0, chats: 0),
                    "with no search the sidebar is as it was, even with no chats at all")
        try require(SidebarSearch.showsProjects(query: "garden", projects: 1) && !SidebarSearch.nothingMatched(query: "garden", projects: 1, chats: 0),
                    "a search that matches a project keeps the Projects heading and says nothing else")
        try require(!SidebarSearch.showsProjects(query: "compost", projects: 0) && !SidebarSearch.nothingMatched(query: "compost", projects: 0, chats: 2),
                    "a search that matches only chats outside a project hides the Projects heading and shows those chats")
        try require(!SidebarSearch.showsProjects(query: "Desk checklist", projects: 0) && SidebarSearch.nothingMatched(query: "Desk checklist", projects: 0, chats: 0),
                    "a search that matches nothing hides the Projects heading and says so")
        try require(SidebarSearch.line("Desk checklist") == "No chats match \u{201C}Desk checklist\u{201D}.", "the line names what was searched for")
        let long = SidebarSearch.line(String(repeating: "seedling ", count: 12))
        try require(long.unicodeScalars.count <= SidebarSearch.shownScalars + 20 && long.hasSuffix("...\u{201D}."), "a very long search is cut short in the line")
        for text in [SidebarSearch.line("Desk checklist"), SidebarSearch.clear] {
            try require(!text.localizedCaseInsensitiveContains("vera") && !text.contains("\u{2014}") && !text.contains("\u{2013}"), "the words are plain: \(text)")
        }
    }
}

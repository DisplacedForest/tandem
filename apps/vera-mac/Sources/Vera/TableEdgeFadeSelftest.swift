import Foundation

extension SelfTest {
    static func runTableEdgeFade() throws {
        let require = NativeTaskFixture.require
        let none = TableEdgeSides()
        try require(TableEdgeFade.sides(content: 300, space: 400, offset: 0) == none, "A table that fits has no fade")
        try require(TableEdgeFade.sides(content: 400, space: 400, offset: 0) == none, "A table that exactly fits has no fade")
        try require(TableEdgeFade.sides(content: 400.5, space: 400, offset: 0) == none, "A hair over the space is not treated as cut")
        try require(TableEdgeFade.sides(content: 0, space: 0, offset: 0) == none, "Nothing measured yet has no fade")
        try require(TableEdgeFade.sides(content: 700, space: 400, offset: 0) == TableEdgeSides(leading: false, trailing: true),
                    "A wider table at rest fades on the right only")
        try require(TableEdgeFade.sides(content: 700, space: 400, offset: 120) == TableEdgeSides(leading: true, trailing: true),
                    "Scrolled partway, both sides fade")
        try require(TableEdgeFade.sides(content: 700, space: 400, offset: 300) == TableEdgeSides(leading: true, trailing: false),
                    "Scrolled to the end, only the left side fades")
        try require(TableEdgeFade.sides(content: 700, space: 400, offset: 340) == TableEdgeSides(leading: true, trailing: false),
                    "A bounce past the end still reads as the end")
        try require(TableEdgeFade.sides(content: 700, space: 400, offset: -30) == TableEdgeSides(leading: false, trailing: true),
                    "A bounce before the start still reads as the start")
        try require(TableEdgeFade.sides(content: 700, space: 760, offset: 120) == none, "Widening the window until the table fits removes the fade")
        try require(TableEdgeFade.sides(content: 700, space: 500, offset: 0) == TableEdgeSides(leading: false, trailing: true),
                    "Narrowing the window until it no longer fits brings the fade back")
        print("  table edge fade OK (fits, exact fit, at rest, partway, at the end, bounce, width changes)")
    }
}

import SwiftUI

struct TableEdgeSides: Equatable {
    var leading = false
    var trailing = false
}

enum TableEdgeFade {
    static let width: CGFloat = 28
    static let slack: CGFloat = 1

    static func sides(content: CGFloat, space: CGFloat, offset: CGFloat) -> TableEdgeSides {
        guard content > 0, space > 0, content > space + slack else { return TableEdgeSides() }
        let reach = content - space
        let scrolled = min(max(offset, 0), reach)
        return TableEdgeSides(leading: scrolled > slack, trailing: reach - scrolled > slack)
    }
}

struct TableScroll<Label: View>: View {
    let label: Label
    @State private var content: CGFloat = 0
    @State private var space: CGFloat = 0
    @State private var offset: CGFloat = 0

    var body: some View {
        let sides = TableEdgeFade.sides(content: content, space: space, offset: offset)
        ScrollView(.horizontal) {
            label.fixedSize(horizontal: true, vertical: false)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { content = $0 }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { space = $0 }
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { _, next in offset = next }
        .mask {
            HStack(spacing: 0) {
                edge(sides.leading, from: .leading)
                Rectangle()
                edge(sides.trailing, from: .trailing)
            }
        }
    }

    private func edge(_ fades: Bool, from side: UnitPoint) -> some View {
        LinearGradient(colors: [fades ? .clear : .black, .black], startPoint: side, endPoint: side == .leading ? .trailing : .leading)
            .frame(width: TableEdgeFade.width)
    }
}

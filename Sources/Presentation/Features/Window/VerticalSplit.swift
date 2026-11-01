import AppKit
import SwiftUI

struct SplitLayout: Layout {
    let axis: Axis
    let fraction: CGFloat
    let firstMin: CGFloat
    let secondMin: CGFloat
    let collapsedSecond: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 800, height: 600))
    }

    func firstLength(total: CGFloat) -> CGFloat {
        if collapsedSecond { return max(0, total - 1) }
        let available = max(total - 1, 0)
        let upper = max(firstMin, available - secondMin)
        return min(max(available * fraction, firstMin), upper)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let total = axis == .vertical ? bounds.height : bounds.width
        let first = firstLength(total: total)
        let second = max(0, total - first - 1)
        if axis == .vertical {
            subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: first))
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + first), proposal: ProposedViewSize(width: bounds.width, height: 1))
            subviews[2].place(at: CGPoint(x: bounds.minX, y: bounds.minY + first + 1), proposal: ProposedViewSize(width: bounds.width, height: second))
        } else {
            subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: first, height: bounds.height))
            subviews[1].place(at: CGPoint(x: bounds.minX + first, y: bounds.minY), proposal: ProposedViewSize(width: 1, height: bounds.height))
            subviews[2].place(at: CGPoint(x: bounds.minX + first + 1, y: bounds.minY), proposal: ProposedViewSize(width: second, height: bounds.height))
        }
    }
}

struct SplitHandle: View {
    let axis: Axis
    let onDrag: (CGFloat) -> Void
    let onDragEnd: () -> Void
    let onDoubleClick: () -> Void

    var body: some View {
        Rectangle()
            .fill(PWColor.borderSubtle)
            .overlay {
                Color.clear
                    .frame(width: axis == .horizontal ? 6 : nil, height: axis == .vertical ? 6 : nil)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        let cursor: NSCursor = axis == .vertical ? .resizeUpDown : .resizeLeftRight
                        if inside { cursor.push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                onDrag(axis == .vertical ? value.translation.height : value.translation.width)
                            }
                            .onEnded { _ in onDragEnd() }
                    )
                    .onTapGesture(count: 2, perform: onDoubleClick)
            }
            .zIndex(1)
    }
}

struct VerticalSplit<Top: View, Bottom: View>: View {
    let topMin: CGFloat
    let bottomMin: CGFloat
    let topFraction: CGFloat
    @ViewBuilder var top: Top
    @ViewBuilder var bottom: Bottom
    @State private var fraction: CGFloat?
    @State private var dragStart: CGFloat?
    @State private var bottomCollapsed = false
    @State private var totalHeight: CGFloat = 0

    var body: some View {
        let layout = SplitLayout(axis: .vertical, fraction: fraction ?? topFraction, firstMin: topMin, secondMin: bottomMin, collapsedSecond: bottomCollapsed)
        layout {
            top
            SplitHandle(axis: .vertical) { delta in
                guard totalHeight > 1 else { return }
                let start = dragStart ?? layout.firstLength(total: totalHeight)
                dragStart = start
                fraction = (start + delta) / (totalHeight - 1)
            } onDragEnd: {
                dragStart = nil
            } onDoubleClick: {
                bottomCollapsed.toggle()
            }
            bottom
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            totalHeight = height
        }
    }
}

struct HorizontalSplit<Leading: View, Trailing: View>: View {
    let minWidth: CGFloat
    @Binding var fraction: Double
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing
    @State private var totalWidth: CGFloat = 0
    @State private var dragStart: CGFloat?

    var body: some View {
        let layout = SplitLayout(axis: .horizontal, fraction: CGFloat(fraction), firstMin: minWidth, secondMin: minWidth, collapsedSecond: false)
        layout {
            leading
            SplitHandle(axis: .horizontal) { delta in
                guard totalWidth > 1 else { return }
                let start = dragStart ?? layout.firstLength(total: totalWidth)
                dragStart = start
                let available = totalWidth - 1
                let width = min(max(start + delta, minWidth), max(minWidth, available - minWidth))
                fraction = Double(width / available)
            } onDragEnd: {
                dragStart = nil
            } onDoubleClick: {
                fraction = 0.5
            }
            trailing
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { width in
            totalWidth = width
        }
    }
}

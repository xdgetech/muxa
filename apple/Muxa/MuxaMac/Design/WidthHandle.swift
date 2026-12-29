import SwiftUI

/// The edge between two columns, wider to the pointer than the line it is on.
/// Drag it to resize; what a double-click does is up to the caller.
struct WidthHandle: View {
    static let width: CGFloat = 10
    /// How far the pointer is from where the drag began, to the right.
    let dragged: (CGFloat) -> Void
    let ended: () -> Void
    var doubleClicked: () -> Void = {}

    var body: some View {
        Color.clear
            .frame(width: Self.width)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(
                // Global: the handle itself moves with the drag.
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { dragged($0.translation.width) }
                    .onEnded { _ in ended() }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded(doubleClicked))
    }
}

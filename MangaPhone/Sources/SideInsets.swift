import SwiftUI

// iPhone Duo (iOS 27.1+) puts the clock, camera and the tab bar in a column along one side edge, as a leading or
// trailing safe-area inset. Like Safari, page backgrounds, artwork and carousels run under that column and only
// text and controls stay clear of it. On other iPhones the side insets are 0 and nothing changes.

extension EnvironmentValues {
    /// The window's leading and trailing safe-area insets, read once in RootView (top and bottom are 0).
    @Entry var screenSideInsets = EdgeInsets()
    /// The side insets the nearest full-bleed container gave up; 0 outside one. Paddings inside it add these.
    @Entry var sideInsets = EdgeInsets()
}

extension View {
    /// Runs this scroll view or background under the side column on both sides. Its content gets `sideInsets`,
    /// so `sidePadding` and `sideMargins` inside it keep text and controls out of the column.
    func fullBleed() -> some View { modifier(FullBleed()) }

    /// Design padding on both sides plus the side column's inset on that side.
    func sidePadding(_ length: CGFloat) -> some View { modifier(SidePadding(length: length)) }

    /// Horizontal scroll rows: the row spans the full width; its first and last items start at the design margin
    /// plus the column's inset, so cards scroll under the column.
    func sideMargins(_ length: CGFloat) -> some View { modifier(SideMargins(length: length)) }
}

private struct FullBleed: ViewModifier {
    @Environment(\.screenSideInsets) private var screen
    func body(content: Content) -> some View {
        content
            .environment(\.sideInsets, screen)
            .ignoresSafeArea(.container, edges: screen.leading > 0 || screen.trailing > 0 ? .horizontal : [])
    }
}

private struct SidePadding: ViewModifier {
    let length: CGFloat
    @Environment(\.sideInsets) private var insets
    func body(content: Content) -> some View {
        content.padding(.leading, length + insets.leading).padding(.trailing, length + insets.trailing)
    }
}

private struct SideMargins: ViewModifier {
    let length: CGFloat
    @Environment(\.sideInsets) private var insets
    func body(content: Content) -> some View {
        content
            .contentMargins(.leading, length + insets.leading, for: .scrollContent)
            .contentMargins(.trailing, length + insets.trailing, for: .scrollContent)
    }
}

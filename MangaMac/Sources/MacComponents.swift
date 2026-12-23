import SwiftUI
import AppKit
import MangaKit

// Manga's own Mac controls, in the house style of BlackBox (BlackBoxMac/Sources/MacComponents.swift):
// a dark floating menu drawn as a borderless panel, a sliding segmented pill, plain hover rows.
// No stock Menu / Picker / segmented Picker / Form. Text sizes only from Theme.Font.

enum Metrics {
    static let sidebarWidth: CGFloat = 150
    static let railWidth: CGFloat = 80   // wide enough for the window buttons
    static let margin: CGFloat = 8
    /// Where page content starts: sidebar panel + both margins + the page's own 32 pt padding (mockup .page).
    static let leading: CGFloat = sidebarWidth + margin * 2 + 32
    static let trailing: CGFloat = 40
    static let coverWidth: CGFloat = 148
    static let rowGap: CGFloat = 24
    static let rhythm: CGFloat = 30
}

extension Theme {
    static let hover = Color.white.opacity(0.07)
    static let menuFill = Color(hex: 0x1D1F24)
    static let amberInk = Color(hex: 0xFFD089)
}

// MARK: Menu

struct MenuItem: Identifiable {
    enum Kind { case row, header, divider }
    let id = UUID()
    var kind: Kind = .row
    var title = ""
    var detail: String?
    var icon: String?
    var dot: Color?
    var checked = false
    var enabled = true
    var destructive = false
    var action: (() -> Void)?

    static func button(_ title: String, icon: String? = nil, detail: String? = nil, dot: Color? = nil, checked: Bool = false,
                       enabled: Bool = true, destructive: Bool = false, _ action: @escaping () -> Void) -> MenuItem {
        MenuItem(title: title, detail: detail, icon: icon, dot: dot, checked: checked, enabled: enabled, destructive: destructive, action: action)
    }
    static func header(_ title: String) -> MenuItem { MenuItem(kind: .header, title: title) }
    static var divider: MenuItem { MenuItem(kind: .divider) }
}

/// The floating menu: a borderless panel drawn by the app, closes on a click outside or Esc.
@MainActor final class MenuPresenter {
    static let shared = MenuPresenter()
    private final class Panel: NSPanel { override var canBecomeKey: Bool { true } }
    private var panel: Panel?
    private var monitors: [Any] = []
    private var onClose: (() -> Void)?
    private var anchorRect: NSRect = .zero
    static let inset: CGFloat = 28
    var isOpen: Bool { panel != nil }

    /// Opens under (or above) `anchor`.
    func show<Content: View>(_ content: Content, anchor: NSView, above: Bool = false, close: @escaping () -> Void) {
        guard let window = anchor.window else { return }
        let rect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        present(content, window: window, anchorRect: rect, above: above, alignRight: rect.midX > window.frame.midX, close: close)
    }

    /// Opens with its top-left corner at a screen point (right-click menus).
    func show<Content: View>(_ content: Content, at point: NSPoint, in window: NSWindow, close: @escaping () -> Void = {}) {
        present(content, window: window, anchorRect: NSRect(x: point.x, y: point.y, width: 0, height: 0), above: false, alignRight: false, close: close)
    }

    private func present<Content: View>(_ content: Content, window: NSWindow, anchorRect rect: NSRect, above: Bool, alignRight: Bool, close: @escaping () -> Void) {
        dismiss()
        anchorRect = rect
        let inset = Self.inset
        let host = NSHostingView(rootView: MenuChrome(above: above) { content }.padding(inset).environment(\.colorScheme, .dark))
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        host.sizingOptions = []
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? rect
        var x = alignRight ? rect.maxX - size.width + inset : rect.minX - inset
        x = min(max(x, screen.minX + 8 - inset), screen.maxX - size.width + inset - 8)
        var y = above ? rect.maxY + 6 - inset : rect.minY - 6 - size.height + inset
        if !above && y < screen.minY { y = rect.maxY + 6 - inset }
        let panel = Panel(contentRect: NSRect(x: x, y: y, width: size.width, height: size.height),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false; panel.level = .popUpMenu
        panel.contentView = host; panel.isReleasedWhenClosed = false; panel.hidesOnDeactivate = true
        window.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
        onClose = close
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { e in
            nonisolated(unsafe) let event = e
            let consume: Bool = MainActor.assumeIsolated {
                let presenter = MenuPresenter.shared
                guard let panel = presenter.panel else { return false }
                if event.window === panel { return false }
                let point = event.window.map { $0.convertPoint(toScreen: event.locationInWindow) } ?? NSEvent.mouseLocation
                let onAnchor = presenter.anchorRect.width > 0 && presenter.anchorRect.insetBy(dx: -2, dy: -2).contains(point)
                presenter.dismiss()
                return onAnchor
            }
            return consume ? nil : e
        } as Any)
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            nonisolated(unsafe) let event = e
            let consume: Bool = MainActor.assumeIsolated {
                if event.keyCode == 53 { MenuPresenter.shared.dismiss(); return true }
                return false
            }
            return consume ? nil : e
        } as Any)
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { _ in
            Task { @MainActor in MenuPresenter.shared.dismiss() }
        } as Any)
    }

    func dismiss() {
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors = []
        if let panel { panel.parent?.removeChildWindow(panel); panel.orderOut(nil) }
        panel = nil
        let close = onClose; onClose = nil; close?()
    }
}

struct MenuChrome<Content: View>: View {
    var above: Bool
    @ViewBuilder var content: Content
    @State private var shown = false
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        content
            .background(shape.fill(Theme.menuFill))
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.16), .white.opacity(0.06)], startPoint: .top, endPoint: .bottom), lineWidth: 0.75))
            .clipShape(shape)
            .shadow(color: .black.opacity(0.6), radius: 24, y: 14).shadow(color: .black.opacity(0.3), radius: 3, y: 1)
            .scaleEffect(shown ? 1 : 0.95, anchor: above ? .bottom : .top)
            .offset(y: shown ? 0 : (above ? 6 : -6)).opacity(shown ? 1 : 0)
            .onAppear { withAnimation(.spring(response: 0.22, dampingFraction: 0.82)) { shown = true } }
    }
}

struct MenuList: View {
    var items: [MenuItem]
    var width: CGFloat = 268
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { item in
                switch item.kind {
                case .divider:
                    Rectangle().fill(Theme.hair).frame(height: 1).padding(.vertical, 4).padding(.horizontal, 8)
                case .header:
                    Text(item.title.uppercased()).font(Theme.Font.meta.weight(.semibold)).foregroundStyle(Theme.ink3)
                        .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 4)
                case .row:
                    MenuRow(item: item) {
                        MenuPresenter.shared.dismiss()
                        if let action = item.action { DispatchQueue.main.async { action() } }
                    }
                }
            }
        }
        .padding(8).frame(width: width)
    }
}

private struct MenuRow: View {
    var item: MenuItem
    var action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let dot = item.dot { Circle().fill(dot).frame(width: 7, height: 7).padding(.trailing, 2) }
                if let icon = item.icon {
                    Image(systemName: icon).frame(width: 18)
                        .foregroundStyle(item.destructive ? Theme.red : (hover ? Theme.ink : Theme.ink2))
                }
                Text(item.title).font(Theme.Font.body.weight(.medium)).lineLimit(1)
                    .foregroundStyle(item.destructive ? Theme.red : Theme.ink)
                Spacer(minLength: 12)
                if let detail = item.detail { Text(detail).font(Theme.Font.meta).foregroundStyle(Theme.ink3).lineLimit(1) }
                if item.checked { Image(systemName: "checkmark").foregroundStyle(Theme.ink2).imageScale(.small) }
            }
            .padding(.horizontal, 8).frame(height: 34)
            .background(hover && item.enabled ? (item.destructive ? Theme.red.opacity(0.12) : Theme.hover) : .clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!item.enabled).opacity(item.enabled ? 1 : 0.45).onHover { hover = $0 }
    }
}

/// Finds the NSView behind a SwiftUI button so its menu can open right under it.
struct AnchorView: NSViewRepresentable {
    let box: AnchorBox
    func makeNSView(context: Context) -> NSView { let v = NSView(); box.view = v; return v }
    func updateNSView(_ v: NSView, context: Context) { box.view = v }
}
final class AnchorBox { weak var view: NSView? }

/// A button that opens a Manga menu under it.
struct MenuButton<Label: View>: View {
    var help = ""
    var width: CGFloat = 268
    var above = false
    var items: () -> [MenuItem]
    @ViewBuilder var label: (_ open: Bool) -> Label
    @State private var open = false
    @State private var box = AnchorBox()
    var body: some View {
        Button {
            guard !open, let anchor = box.view else { return }
            open = true
            MenuPresenter.shared.show(MenuList(items: items(), width: width), anchor: anchor, above: above) { open = false }
        } label: { label(open) }
        .buttonStyle(.plain).help(help)
        .background(AnchorView(box: box))
        .onDisappear { if open { MenuPresenter.shared.dismiss() } }
    }
}

/// Catches right-clicks over a SwiftUI view (left clicks and hovers pass straight through).
struct RightClickCatcher: NSViewRepresentable {
    var action: (NSPoint, NSWindow) -> Void
    func makeNSView(context: Context) -> CatcherView { let v = CatcherView(); v.action = action; return v }
    func updateNSView(_ v: CatcherView, context: Context) { v.action = action }
    final class CatcherView: NSView {
        var action: ((NSPoint, NSWindow) -> Void)?
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let type = NSApp.currentEvent?.type, type == .rightMouseDown || type == .rightMouseUp else { return nil }
            return super.hitTest(point)
        }
        override func rightMouseDown(with event: NSEvent) {
            guard let window else { return }
            action?(window.convertPoint(toScreen: event.locationInWindow), window)
        }
    }
}

extension View {
    /// Right-click opens a Manga menu at the pointer.
    func rightClickMenu(_ items: @escaping () -> [MenuItem]) -> some View {
        overlay(RightClickCatcher { point, window in
            MenuPresenter.shared.show(MenuList(items: items(), width: 240), at: point, in: window)
        })
    }
}

// MARK: Segmented pill

/// A sliding segmented control (mockup .seg): charcoal track, the chosen segment lifts onto surface-3.
struct SlidingSegmented<Value: Hashable>: View {
    var options: [(Value, String)]
    @Binding var selection: Value
    @Namespace private var ns
    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { option in
                let on = selection == option.0
                Button {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) { selection = option.0 }
                } label: {
                    Text(option.1).font(Theme.Font.body.weight(.medium)).monospacedDigit()
                        .foregroundStyle(on ? Theme.ink : Theme.ink2).lineLimit(1).fixedSize()
                        .padding(.horizontal, 12).frame(height: 28)
                        .background {
                            if on {
                                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.surface3)
                                    .shadow(color: .black.opacity(0.35), radius: 1.5, y: 1)
                                    .matchedGeometryEffect(id: "seg", in: ns)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.hair, lineWidth: 0.5))
        .fixedSize()
    }
}

// MARK: Buttons

/// Capsule buttons from tokens.css .btn: accent primary, surface-3 secondary.
struct CapsuleButtonStyle: ButtonStyle {
    @Environment(\.sectionAccent) private var accent
    var primary = false
    var height: CGFloat = 40
    var padding: CGFloat = 20
    func makeBody(configuration: Configuration) -> some View {
        Hover { hover in
            configuration.label
                .font(Theme.Font.bodyStrong).foregroundStyle(.white)
                .padding(.horizontal, padding).frame(height: height)
                .background(Capsule().fill(primary ? accent : Theme.surface3))
                .overlay(Capsule().fill(.white.opacity(configuration.isPressed ? 0.12 : (hover ? 0.06 : 0))))
                .contentShape(Capsule())
        }
    }
}

/// Round icon button (series page download / more).
struct RoundButtonStyle: ButtonStyle {
    var size: CGFloat = 40
    var fill: Color = Theme.surface3
    func makeBody(configuration: Configuration) -> some View {
        Hover { hover in
            configuration.label
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(Circle().fill(fill))
                .overlay(Circle().fill(.white.opacity(configuration.isPressed ? 0.14 : (hover ? 0.07 : 0))))
                .contentShape(Circle())
        }
    }
}

/// Plain text button with a hover tint.
struct LinkButtonStyle: ButtonStyle {
    @Environment(\.sectionAccent) private var accent
    var color: Color? = nil
    func makeBody(configuration: Configuration) -> some View {
        let tint = color ?? accent
        Hover { hover in
            configuration.label.foregroundStyle(tint.opacity(configuration.isPressed ? 0.7 : (hover ? 0.85 : 1)))
                .frame(minHeight: 24).contentShape(Rectangle())
        }
    }
}

/// Gives a view its own hover state.
struct Hover<Content: View>: View {
    @ViewBuilder var content: (Bool) -> Content
    @State private var hover = false
    var body: some View { content(hover).onHover { hover = $0 } }
}

// MARK: Small pieces

struct ProgressRing: View {
    @Environment(\.sectionAccent) private var accent
    var fraction: Double
    var size: CGFloat = 18
    var body: some View {
        ZStack {
            Circle().stroke(Theme.ink3.opacity(0.4), lineWidth: 2)
            Circle().trim(from: 0, to: max(0.03, min(fraction, 1))).stroke(accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: size, height: size)
        .animation(.easeOut(duration: 0.2), value: fraction)
    }
}

/// Grey chip for genres (tokens.css .chip).
struct GenreChip: View {
    let text: String
    var body: some View {
        Text(text).font(Theme.Font.meta).foregroundStyle(Theme.ink2)
            .padding(.horizontal, 11).frame(height: 26)
            .background(Capsule().fill(Theme.surface2))
    }
}

/// Section heading with optional grey note and trailing link (mockup h2).
struct SectionHeader: View {
    let title: String
    var note: String?
    var link: String?
    var onLink: (() -> Void)?
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(Theme.Font.section)
            if let note { Text(note).font(Theme.Font.body.weight(.medium)).foregroundStyle(Theme.ink3) }
            Spacer(minLength: 8)
            if let link, let onLink {
                Button(link, action: onLink).buttonStyle(LinkButtonStyle()).font(Theme.Font.body.weight(.medium))
            }
        }
    }
}

/// Centered empty / error message with an optional button.
struct EmptyMessage: View {
    let icon: String
    let title: String
    let message: String
    var action: String?
    var onAction: (() -> Void)?
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 30, weight: .light)).foregroundStyle(Theme.ink3)
            Text(title).font(Theme.Font.section)
            Text(message).font(Theme.Font.body).foregroundStyle(Theme.ink2).multilineTextAlignment(.center).frame(maxWidth: 420)
            if let action, let onAction {
                Button(action, action: onAction).buttonStyle(CapsuleButtonStyle(primary: true, height: 36, padding: 18)).padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 60)
    }
}

/// Shimmer-free skeleton block.
struct SkeletonBar: View {
    var width: CGFloat?
    var height: CGFloat = 12
    var color: Color = Theme.surface2
    var body: some View {
        RoundedRectangle(cornerRadius: height / 2).fill(color).frame(width: width, height: height)
    }
}

// MARK: Window buttons

/// Moves the close / minimise / zoom buttons to a given spot (inside the floating sidebar, or the
/// reader's top bar) and can hide them with the reader's controls. Same approach as BlackBox.
struct TrafficLights: NSViewRepresentable {
    var x: CGFloat
    var centerY: CGFloat
    var hidden = false
    func makeNSView(context: Context) -> Probe { let v = Probe(); v.x = x; v.centerY = centerY; v.hiddenButtons = hidden; return v }
    func updateNSView(_ v: Probe, context: Context) {
        if v.x != x || v.centerY != centerY || v.hiddenButtons != hidden {
            v.x = x; v.centerY = centerY; v.hiddenButtons = hidden; v.layoutButtons()
            // Run again after transitions finish (the reader's own probe can lay out last while it animates away).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak v] in v?.layoutButtons() }
        }
    }
    final class Probe: NSView {
        var x: CGFloat = 20
        var centerY: CGFloat = 28
        var hiddenButtons = false
        nonisolated(unsafe) private var observers: [Any] = []
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach { NotificationCenter.default.removeObserver($0) }; observers = []
            guard let window else { return }
            for name in [NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification, NSWindow.didExitFullScreenNotification,
                         NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.layoutButtons() }
                })
            }
            DispatchQueue.main.async { [weak self] in self?.layoutButtons() }
        }
        func layoutButtons() {
            guard let window else { return }
            let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
            for kind in kinds { window.standardWindowButton(kind)?.isHidden = hiddenButtons && !window.styleMask.contains(.fullScreen) }
            guard !window.styleMask.contains(.fullScreen), let close = window.standardWindowButton(.closeButton),
                  let titlebar = close.superview, let container = titlebar.superview else { return }
            let height = centerY * 2
            container.frame = NSRect(x: container.frame.minX, y: window.frame.height - height, width: container.frame.width, height: height)
            titlebar.frame = NSRect(x: titlebar.frame.minX, y: 0, width: titlebar.frame.width, height: height)
            for (i, kind) in kinds.enumerated() {
                guard let b = window.standardWindowButton(kind) else { continue }
                b.setFrameOrigin(NSPoint(x: x + CGFloat(i) * 20, y: height - centerY - b.frame.height / 2))
            }
        }
        deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }
    }
}

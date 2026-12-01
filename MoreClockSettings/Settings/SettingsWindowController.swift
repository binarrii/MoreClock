import AppKit
import SwiftUI

/// The helper app owns the Settings window and exits when it closes so SwiftUI view graphs,
/// `TimelineView` timers, and backing stores are reclaimed completely by the OS.
/// Native toolbar tabs: General, Clocks, then About. Each tab sizes the window to its own
/// content, and the window title follows the selected tab, as in System Settings.
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    var onClose: (() -> Void)?
    private(set) var isClosing = false

    init(session: SettingsSession) {
        let tabs = SettingsTabViewController(initialSelectionIndex: session.selectedTabIndex) { index in
            session.setSelectedTab(index)
        }
        tabs.tabStyle = .toolbar
        tabs.addTabViewItem(Self.tab(String(localized: "General"), symbol: "gearshape") { GeneralSettingsView(session: session) })
        tabs.addTabViewItem(Self.tab(String(localized: "Clocks"), symbol: "clock") { ClocksSettingsView(session: session) })
        tabs.addTabViewItem(Self.tab(String(localized: "About"), symbol: "info.circle") { AboutSettingsView(session: session) })
        tabs.restoreSelection()
        tabs.view.userInterfaceLayoutDirection = AppLayout.appKit

        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.contentView?.userInterfaceLayoutDirection = AppLayout.appKit
        let selectedLabel = tabs.tabViewItems.indices.contains(tabs.selectedTabViewItemIndex)
            ? tabs.tabViewItems[tabs.selectedTabViewItemIndex].label
            : nil
        window.title = selectedLabel ?? tabs.title ?? String(localized: "General")
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private static func tab(_ label: String, symbol: String, root: @escaping @MainActor () -> some View) -> NSTabViewItem {
        let controller = LazyTabViewController(title: label) {
            let hosting = NSHostingController(rootView: root().environment(\.layoutDirection, AppLayout.swiftUI))
            hosting.sizingOptions = [.preferredContentSize] // the tab controller resizes the window per tab
            hosting.title = label
            return hosting
        }
        let item = NSTabViewItem(viewController: controller)
        item.label = label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        return item
    }

    func show() {
        guard let window else { return }
        let wasVisible = window.isVisible
        if !wasVisible { window.center() }
        // An LSUIElement app is not active by default. Without activating, the window opens
        // behind the frontmost app.
        NSApp.activate()
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        // macOS 14+ may refuse activation (for example when a background process launched the app).
        // Bring the window forward anyway; it becomes key as soon as the user clicks it.
        window.orderFrontRegardless()
        // Open with nothing focused. Otherwise SwiftUI focuses the first text field (a clock's
        // Name) with its text selected, and one stray keystroke would replace it.
        if !wasVisible {
            DispatchQueue.main.async { window.makeFirstResponder(nil) }
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard !isClosing else { return }
        isClosing = true
        window?.contentViewController = nil
        let onClose = self.onClose
        self.onClose = nil
        DispatchQueue.main.async {
            onClose?()
        }
    }
}

/// Defers creating the SwiftUI `NSHostingController` until the tab is actually selected.
private final class LazyTabViewController: NSViewController {
    private let makeChild: @MainActor () -> NSViewController

    init(title: String, makeChild: @escaping @MainActor () -> NSViewController) {
        self.makeChild = makeChild
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        let container = NSView()
        let child = makeChild()
        addChild(child)
        let childView = child.view
        childView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(childView)
        NSLayoutConstraint.activate([
            childView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            childView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            childView.topAnchor.constraint(equalTo: container.topAnchor),
            childView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        childView.layoutSubtreeIfNeeded()
        preferredContentSize = child.preferredContentSize
        view = container
    }

    override func preferredContentSizeDidChange(for viewController: NSViewController) {
        super.preferredContentSizeDidChange(for: viewController)
        preferredContentSize = viewController.preferredContentSize
    }
}

/// Remembers the last selected tab between openings and launches via the host session.
private final class SettingsTabViewController: NSTabViewController {
    // Adding tabs or loading the view selects the first tab. Capture the previous selection
    // before those callbacks, and don't let them overwrite it while the window is being built.
    private let initialSelectionIndex: Int
    private let onSelectTab: (Int) -> Void
    private var hasRestoredSelection = false

    init(initialSelectionIndex: Int, onSelectTab: @escaping (Int) -> Void) {
        self.initialSelectionIndex = initialSelectionIndex
        self.onSelectTab = onSelectTab
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func restoreSelection() {
        if tabViewItems.indices.contains(initialSelectionIndex) {
            selectedTabViewItemIndex = initialSelectionIndex
        }
        hasRestoredSelection = true
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        if let label = tabViewItem?.label { view.window?.title = label }
        guard hasRestoredSelection else { return }
        onSelectTab(selectedTabViewItemIndex)
        // Switching tabs should not select the first clock's Name text for replacement.
        DispatchQueue.main.async { [weak self] in self?.view.window?.makeFirstResponder(nil) }
    }
}

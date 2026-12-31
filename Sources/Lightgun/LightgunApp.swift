import BarKit
import LightgunCore
import SwiftUI

@main enum Main {
    static func main() {
        if CommandLine.arguments.contains("--permissions") { Permission.printAll(); return }
        if LightgunIdentity.isPreview, let i = CommandLine.arguments.firstIndex(of: "--render"), CommandLine.arguments.indices.contains(i + 1) {
            Snapshots.run(into: URL(fileURLWithPath: CommandLine.arguments[i + 1]), parts: Set(CommandLine.arguments.dropFirst(i + 2)))
        } else { LightgunApp.main() }
    }
}

struct LightgunApp: App {
    @NSApplicationDelegateAdaptor private var delegate: Delegate
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        MenuBarExtra(isInserted: delegate.model.menu.isInserted) {
            MenuViewport {
                LightgunMenu(model: delegate.model, mainWindow: delegate.mainWindow)
            }
            .fixedSize()
            .background { MenuWindowFit() }
        } label: {
            if delegate.model.simulated {
                Label { Text("Preview") } icon: {
                    delegate.model.menu.symbol.image.accessibilityLabel(delegate.model.menu.identity.name)
                }
                .labelStyle(.titleAndIcon)
            } else {
                delegate.model.menu.symbol.image.accessibilityLabel(delegate.model.menu.identity.name)
            }
        }
        .menuBarExtraStyle(.window)
        .onChange(of: delegate.model.menu.enabled, initial: true) { _, enabled in
            delegate.mainWindow.open = openWindow
            delegate.mainWindow.updateMenu(enabled: enabled)
        }

        Window(delegate.model.menu.identity.name, id: MainWindow.id) {
            SettingsView(model: delegate.model, mainWindow: delegate.mainWindow)
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1040, height: 708)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(delegate.launchInDock ? .presented : .suppressed)
    }
}

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    let model = AppModel(simulated: LightgunIdentity.isPreview)
    let mainWindow = MainWindow()
    // Read once. Hiding the icon during a session is not a launch.
    lazy var launchInDock = !model.menu.enabled

    // Aiming, shortcuts and the emergency off key must still work during games.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        model.menu.presence.reveal()
        guard mainWindow.show() else { return true }
        sender.activate()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task { await model.shutDown(); sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
}

/// A closed window must be recreated by SwiftUI. A minimised window already
/// has its inspector selection and should simply return to the foreground.
@MainActor @Observable final class MainWindow {
    /// A replug can reuse the same port while the window is being opened.
    struct Request: Equatable {
        let session: ObjectIdentifier
        let plugIn: UInt64
        let section: Inspector

        init(_ gun: GunSession, _ section: Inspector) {
            session = ObjectIdentifier(gun)
            plugIn = gun.plugIn
            self.section = section
        }

        func resolve(in guns: [GunSession]) -> GunSession? {
            guns.first { $0.plugIn == plugIn && ObjectIdentifier($0) == session }
        }
    }
    var request: Request?
    static let id = "settings"
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored var open: OpenWindowAction?

    @ObservationIgnored private var menuEnabled = true
    @ObservationIgnored private var setupOpen = false
    @ObservationIgnored private let applyPolicy: @MainActor (NSApplication.ActivationPolicy) -> Void

    init(applyPolicy: @escaping @MainActor (NSApplication.ActivationPolicy) -> Void = { policy in
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }) {
        self.applyPolicy = applyPolicy
    }

    // Keep minimised windows in the Dock. A temporary hide on unplug
    // leaves the menu preference alone, so it never adds a Dock icon.
    func updateMenu(enabled: Bool) {
        menuEnabled = enabled
        updatePolicy()
    }

    func attach(_ setup: NSWindow) {
        window = setup
        setOpen(true)
    }

    func closed(_ setup: NSWindow) {
        guard window === setup else { return }
        // SwiftUI can present this same window and view again without a
        // new attachment. Retain the weak reference for close observers.
        setOpen(false)
    }

    private func setOpen(_ isOpen: Bool) {
        guard setupOpen != isOpen else { return }
        setupOpen = isOpen
        updatePolicy()
    }

    private func updatePolicy() {
        applyPolicy(menuEnabled && !setupOpen ? .accessory : .regular)
    }

    func show() -> Bool {
        if let window, window.isVisible || window.isMiniaturized {
            setOpen(true)
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else if let open {
            setOpen(true)
            open(id: Self.id)
        } else {
            return false
        }
        return true
    }
}

/// Forward visibility changes to the camera inspector. Keep window ownership
/// in SwiftUI. Only the setup window changes the app’s Dock presence.
struct WindowSetUp: NSViewRepresentable {
    let owner: MainWindow
    @Binding var visible: Bool

    final class Finder: NSView {
        weak var owner: MainWindow?
        var visibility: Binding<Bool>?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
            center.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
            center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
            guard let window else { return }
            owner?.attach(window)
            window.collectionBehavior.insert(.moveToActiveSpace)
            center.addObserver(self, selector: #selector(presented), name: NSWindow.didBecomeKeyNotification, object: window)
            center.addObserver(self, selector: #selector(closed), name: NSWindow.willCloseNotification, object: window)
            center.addObserver(self, selector: #selector(changed), name: NSWindow.didChangeOcclusionStateNotification, object: window)
            DispatchQueue.main.async { [weak self] in self?.changed() }
        }

        @objc private func presented() {
            if let window { owner?.attach(window) }
        }

        @objc private func closed() {
            visibility?.wrappedValue = false
            if let window { owner?.closed(window) }
        }

        @objc private func changed() {
            guard let window else { return }
            let now = window.occlusionState.contains(.visible)
            if visibility?.wrappedValue != now { visibility?.wrappedValue = now }
        }
    }

    func makeNSView(context: Context) -> Finder {
        let finder = Finder()
        finder.owner = owner
        return finder
    }

    func updateNSView(_ finder: Finder, context: Context) {
        owner.open = context.environment.openWindow
        finder.visibility = $visible
    }
}

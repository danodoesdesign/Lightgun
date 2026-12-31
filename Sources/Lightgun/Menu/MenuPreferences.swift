import BarKit
import SwiftUI

/// Give BarKit's preview identity a separate display name, support folder and album.
enum LightgunIdentity {
    static let standard = AppIdentity(name: "Lightgun", bundleIdentifier: "design.dano.lightgun")
    static let preview: AppIdentity = {
        var identity = standard.previewIdentity
        identity.name = "Lightgun Preview"
        identity.supportDirectoryName = identity.name
        return identity
    }()
    static var isPreview: Bool { Bundle.main.bundleIdentifier == preview.bundleIdentifier }
    static func app(simulated: Bool) -> AppIdentity { simulated ? preview : standard }
}

/// App-wide preferences shared by the menu and the window. The hardware
/// profiles still live in AppSettings. Hiding the icon never ends a session.
@MainActor @Observable final class MenuPreferences {
    private enum Key: String, DefaultsKey { case showInMenuBar }
    static let presets = ["scope", "viewfinder", "target", "gamecontroller.fill", "bolt.fill"]

    private let preferences: Preferences
    let identity: AppIdentity
    let presence: MenuBarPresence
    let login: LoginItemController?
    private(set) var symbol: MenuBarSymbol
    var enabled: Bool {
        didSet {
            preferences.set(enabled, for: Key.showInMenuBar)
            if enabled { presence.reveal() }
        }
    }

    init(simulated: Bool, defaults: UserDefaults = .standard) {
        identity = LightgunIdentity.app(simulated: simulated)
        let store = Preferences(defaults: defaults)
        preferences = store
        presence = MenuBarPresence(preferences: store, key: SharedDefaultsKey.showOnlyWhileConnected, identity: identity)
        enabled = store.bool(Key.showInMenuBar, default: true)
        let saved = store.string(SharedDefaultsKey.menuBarSymbol).flatMap(MenuBarSymbol.init(encoded:))
        if case .name(let name) = saved, MenuBarSymbol(userInput: name) == nil {
            symbol = .name(Self.presets[0])
        } else {
            symbol = saved ?? .name(Self.presets[0])
        }
        login = simulated ? nil : LoginItemController(identity: identity)
        presence.onRemoved = { [weak self] in self?.enabled = false }
    }

    var isInserted: Binding<Bool> {
        Binding(get: { self.enabled && self.presence.isVisible }, set: { inserted in
            if !inserted && self.enabled && self.presence.isVisible { self.presence.itemWasRemoved() }
        })
    }

    @discardableResult
    func setSymbol(_ input: String) -> Bool {
        guard let next = MenuBarSymbol(userInput: input) else { return false }
        symbol = next
        preferences.set(next.encoded, for: SharedDefaultsKey.menuBarSymbol)
        return true
    }
}

struct MenuOptions: View {
    @Bindable var menu: MenuPreferences
    var inWindow = false

    var body: some View {
        SettingsStack {
            if inWindow {
                SettingRow(title: "Show in menu bar", description: "When off, Lightgun stays in the Dock.",
                           isOn: $menu.enabled)
                    .accessibilityLabel("Show in menu bar")
            }
            if menu.enabled {
                MenuBarIconPicker(presets: MenuPreferences.presets, current: menu.symbol, apply: menu.setSymbol)
                SettingRow(title: "Hide when disconnected", description: "Reopen Lightgun to bring back the menu.",
                           isOn: Binding(get: { menu.presence.showsOnlyWhileConnected },
                                         set: menu.presence.setShowsOnlyWhileConnected))
                    .accessibilityLabel("Hide when disconnected")
            }
            if let login = menu.login {
                VStack(alignment: .leading, spacing: MenuTheme.Metrics.labelSpacing) {
                    LaunchAtLoginRow(controller: login)
                    if let error = login.lastError {
                        Text(error).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

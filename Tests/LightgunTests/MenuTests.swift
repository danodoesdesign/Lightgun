import AppKit
import BarKit
import LightgunCore
import LightgunModel
import SwiftUI
import Testing
@testable import Lightgun

@MainActor @Suite(.serialized) struct MenuTests {
    private func withPreferences(_ work: (MenuPreferences, UserDefaults) throws -> Void) throws {
        let domain = "Lightgun.MenuTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        try work(MenuPreferences(simulated: true, defaults: defaults), defaults)
    }

    @Test func previewHasAnIndependentIdentityAndStorage() {
        let real = LightgunIdentity.app(simulated: false)
        let preview = LightgunIdentity.app(simulated: true)
        #expect(real.bundleIdentifier == "design.dano.lightgun")
        #expect(real.supportDirectoryURL.lastPathComponent == "Lightgun")
        #expect(preview.bundleIdentifier == real.previewIdentity.bundleIdentifier)
        #expect(preview.logSubsystem != real.logSubsystem)
        #expect(preview.supportDirectoryURL != real.supportDirectoryURL)
        #expect(preview.supportDirectoryURL.lastPathComponent == "Lightgun Preview")
    }

    @Test func dockFollowsTheSetupWindowAndManualMenuPreference() {
        _ = NSApplication.shared
        var policies: [NSApplication.ActivationPolicy] = []
        let owner = MainWindow { policies.append($0) }
        let setup = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        let other = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        owner.updateMenu(enabled: true)
        #expect(policies == [.accessory])
        owner.attach(setup)
        owner.closed(other)
        #expect(policies.last == .regular)
        owner.closed(setup)
        #expect(policies.last == .accessory)
        // A cached Window can be presented twice and send more than one key notification.
        owner.attach(setup)
        owner.attach(setup)
        #expect(policies == [.accessory, .regular, .accessory, .regular])
        owner.updateMenu(enabled: false)
        owner.closed(setup)
        #expect(policies.last == .regular)
        owner.updateMenu(enabled: true)
        #expect(policies.last == .accessory)
    }

    @Test func guidedPreviewPlaysOnlyOnTheFirstOpenAndCanBeReplayed() async {
        _ = NSApplication.shared
        let model = AppModel(simulated: true)
        let end = hostTime() + 6
        while !model.canPlayDemo && hostTime() < end { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(model.canPlayDemo)
        #expect(model.guns.map(\.settings.mode) == [.pointerOnClick, .pointerOnClick])
        #expect(model.guns.map { $0.settings.current[.trigger].action } == [.click(.left), .click(.right)])
        let dismissed = Task { await model.playDemoOnOpen() }
        dismissed.cancel()
        await dismissed.value
        #expect(!model.demoRunning)
        await model.playDemoOnOpen()
        #expect(model.demoRunning)
        model.stopDemo()
        await model.playDemoOnOpen()
        #expect(!model.demoRunning)
        model.toggleDemo()
        #expect(model.demoRunning)
        await model.shutDown()
        #expect(!model.demoRunning)
    }

    @Test func hideReconnectRevealAndRemove() throws {
        try withPreferences { menu, defaults in
            #expect(menu.login == nil)
            #expect(menu.isInserted.wrappedValue)
            menu.presence.setShowsOnlyWhileConnected(true)
            // A change in the open menu must not dismiss it under the pointer.
            #expect(menu.isInserted.wrappedValue)
            menu.presence.isConnected = true
            #expect(menu.isInserted.wrappedValue)
            menu.presence.isConnected = false
            #expect(!menu.isInserted.wrappedValue)
            // The system binding may echo a programmatic hide.
            menu.isInserted.wrappedValue = false
            #expect(menu.enabled)
            menu.presence.reveal()
            #expect(menu.isInserted.wrappedValue)
            // Command-dragging the item away hides it without quitting.
            menu.isInserted.wrappedValue = false
            #expect(!menu.enabled)
            let restored = MenuPreferences(simulated: true, defaults: defaults)
            #expect(!restored.enabled && restored.presence.showsOnlyWhileConnected)
            restored.enabled = true
            #expect(restored.isInserted.wrappedValue)
        }
    }

    @Test func validatedSymbolPersistsAndBadInputKeepsTheCurrentIcon() throws {
        try withPreferences { menu, defaults in
            #expect(menu.symbol == .name("scope"))
            for name in MenuPreferences.presets {
                #expect(menu.setSymbol(name))
                #expect(menu.symbol == .name(name))
            }
            #expect(menu.setSymbol("  star.fill "))
            #expect(!menu.setSymbol("no.such.lightgun.symbol"))
            #expect(!menu.setSymbol(""))
            #expect(MenuPreferences(simulated: true, defaults: defaults).symbol == .name("star.fill"))
            defaults.set("not.an.icon", forKey: SharedDefaultsKey.menuBarSymbol.rawValue)
            #expect(MenuPreferences(simulated: true, defaults: defaults).symbol == .name("scope"))
        }
    }

    @Test func rapidPressAndReleaseKeepsBothDevicesIndependent() {
        var red = GunInputs(), blue = GunInputs()
        let start = red
        red.report([.trigger, .frontLeft])
        blue.report([.pump])
        red.report([])
        #expect(red.pressed(since: start) == [.trigger, .frontLeft])
        #expect(blue.pressed(since: start) == [.pump])
        let previous = blue
        blue.report([.pump])
        #expect(blue.pressed(since: previous).isEmpty)
    }

    @Test func expandedMenuFitsAShortDisplay() async {
        _ = NSApplication.shared
        let model = AppModel(simulated: true)
        let menu = MenuViewport(maxHeight: 360) {
            LightgunMenu(model: model, controlsExpanded: true, settingsExpanded: true)
        }
        .environment(\.modelStills, true)
        let host = NSHostingView(rootView: menu)
        #expect(host.fittingSize == CGSize(width: MenuTheme.Metrics.width, height: 360))
        await model.shutDown()
    }

    @Test func collapsedMenuKeepsItsTopEdge() async {
        _ = NSApplication.shared
        let width = MenuTheme.Metrics.width
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: width, height: 826),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let top = window.frame.maxY
        let probe = MenuWindowFit.Measure()
        window.contentView?.addSubview(probe)
        // Emulate the menu-bar host keeping its expanded height.
        probe.setFrameSize(CGSize(width: width, height: 641))
        probe.setFrameSize(CGSize(width: width, height: 442))
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(window.frame.height == 442)
        #expect(window.frame.maxY == top)
        #expect(window.frame.width == width)
        #expect(probe.hitTest(.zero) == nil)
        window.contentView = nil
    }

    @Test func shelfFollowsUSBAndNeverRoutesToAReplacement() async throws {
        _ = NSApplication.shared
        let model = AppModel(simulated: true)
        let first = model.guns[0], second = model.guns[1]
        let limit = hostTime() + 6
        while !model.canPlayDemo && hostTime() < limit { try? await Task.sleep(for: .milliseconds(20)) }
        #expect(model.canPlayDemo)
        #expect(model.menu.presence.isConnected)
        let pair = MenuDevices(model)
        #expect(pair.state == .both)
        #expect(pair.selected(1)?.gun === second)
        first.settings.name = "Player with a very long name"
        second.settings.name = "Player with a very long name"
        let named = MenuDevices(model)
        #expect(named.label(for: named.first) == "Gun 1")
        #expect(named.label(for: named.second) == "Gun 2")
        #expect(named.first.name == first.settings.name)
        let request = MainWindow.Request(second, .buttons)
        #expect(request.section == .buttons)
        #expect(request.resolve(in: model.guns) === second)
        second.settings.on = false
        #expect(MenuDevices(model).state == .both)
        #expect(!second.modelActive && first.modelActive)
        model.refreshDevices()
        #expect(!second.settings.on)
        #expect(model.guns.count == 2)
        #expect(model.guns[0] === first && model.guns[1] === second)
        model.disconnectPretend(first)
        let solo = MenuDevices(model)
        #expect(solo.state == .secondary)
        #expect(solo.selected(0)?.gun === second)
        #expect(solo.selected(1)?.gun === second)
        #expect(request.resolve(in: model.guns) === second)
        model.disconnectPretend(second)
        #expect(MenuDevices(model).state == .empty)
        #expect(MenuDevices(model).selected(1) == nil)
        #expect(!model.menu.presence.isConnected)
        #expect(request.resolve(in: model.guns) == nil)
        await model.shutDown()
    }
}

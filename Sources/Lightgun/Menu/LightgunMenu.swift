import BarKit
import LightgunCore
import SwiftUI

/// One menu-bar scene over the window's live model. BarKit provides the
/// layout, controls, keyboard hints, scrolling and motion preferences.
struct LightgunMenu: View {
    let model: AppModel
    var mainWindow: MainWindow?
    @State var controlsExpanded = false
    @State var settingsExpanded = false
    @State private var preferredPlace = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow

    private var guidedPreview: Bool {
        mainWindow != nil && model.simulated && CommandLine.arguments.contains("--demo")
    }

    var body: some View {
        let devices = MenuDevices(model)
        VStack(alignment: .leading, spacing: MenuTheme.Metrics.sectionSpacing) {
            GunShelf(devices: devices, configure: configure)

            if let selected = devices.selected(preferredPlace), let gun = selected.gun {
                MenuDivider()
                MenuAccordion(title: "Gun controls", detail: devices.editable.count > 1 ? devices.label(for: selected) : nil,
                              expansion: $controlsExpanded) {
                    if devices.editable.count == 2 {
                        DeviceShortcutPicker(primary: devices.label(for: devices.first),
                                             secondary: devices.label(for: devices.second),
                                             editingSecondary: Binding(get: { selected.id == 1 },
                                                                       set: { preferredPlace = $0 ? 1 : 0 }))
                            .accessibilityLabel("Gun to configure")
                            .padding(.horizontal, MenuTheme.Metrics.rowHorizontalPadding)
                    }
                    GunControls(gun: gun, model: model, configure: configure)
                        .id(ObjectIdentifier(gun))
                }
                .padding(.horizontal, MenuTheme.Metrics.rowInset)
            }

            MenuDivider()
            MenuAccordion(expansion: $settingsExpanded) {
                if model.simulated {
                    MenuActionRow(model.demoRunning ? "Stop input demo" : "Play input demo",
                                  insetToMatchStack: false) { model.toggleDemo() }
                        .disabled(!model.demoRunning && !model.canPlayDemo)
                }
                MenuOptions(menu: model.menu)
                MenuActionRow("Global settings…", shortcutHint: "⌘,", insetToMatchStack: false) {
                    showSettings(.screen)
                }
                .keyboardShortcut(",")
            }
            .padding(.horizontal, MenuTheme.Metrics.rowInset)

            MenuDivider()
            VStack(spacing: 0) {
                if model.needsPermission {
                    MenuActionRow("Review permissions…", insetToMatchStack: false) { showSettings(.permissions) }
                }
                if devices.editable.count > 1 {
                    let on = model.guns.contains { $0.settings.on }
                    MenuActionRow(on ? "Turn all guns off" : "Turn all guns on",
                                  shortcutHint: model.powerShortcut, insetToMatchStack: false) {
                        model.turnGuns(on: !on)
                    }
                }
                MenuActionRow("Open setup…", shortcutHint: "⌘O", insetToMatchStack: false) { showWindow() }
                    .keyboardShortcut("o")
                MenuFooterView(appName: model.menu.identity.name,
                               onRefresh: model.refreshDevices, onQuit: { NSApp.terminate(nil) })
            }
            .padding(.horizontal, MenuTheme.Metrics.rowInset)
        }
        .padding(.vertical, MenuTheme.Metrics.verticalInset)
        .frame(width: MenuTheme.Metrics.width)
        .task(id: guidedPreview && model.canPlayDemo) {
            if guidedPreview { await model.playDemoOnOpen() }
        }
    }

    private func configure(_ gun: GunSession, _ section: Inspector) {
        guard model.guns.contains(where: { $0 === gun }) else { return }
        mainWindow?.request = MainWindow.Request(gun, section)
        showWindow()
    }

    private func showSettings(_ page: GlobalPage) {
        model.globalPage = page
        showWindow()
    }

    private func showWindow() {
        dismiss()
        if mainWindow?.show() != true { openWindow(id: MainWindow.id) }
        NSApp.activate()
    }
}

private struct GunControls: View {
    @Bindable var gun: GunSession
    let model: AppModel
    let configure: (GunSession, Inspector) -> Void

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack {
            Text(label)
            Spacer()
            content().frame(width: 155, alignment: .trailing)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MenuTheme.Metrics.sectionSpacing) {
            field("Mode") {
                ModePicker(gun: gun).labelsHidden()
            }
            if gun.settings.mode.aims {
                field("Crosshair") {
                    Picker("Crosshair", selection: $gun.crosshair) {
                        ForEach(Crosshair.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                }
            }
            Divider()
            ForEach([GunButton.trigger, .pump]) { button in
                field(button.title) {
                    ActionPicker(title: button.title, action: $gun.settings.current[button].action,
                                 takesPhotos: gun.settings.mode.takesPhotos, fillsWidth: true)
                }
            }
            .id(gun.settings.mode)
            MenuActionRow("All buttons…") { configure(gun, .buttons) }
        }
        .disabled(gun.inBooth)
        .padding(.horizontal, MenuTheme.Metrics.rowHorizontalPadding)
        if gun.takesPhotos {
            MenuActionRow("Show pictures in Finder", insetToMatchStack: false) {
                model.showPictures(gun.lastPhoto?.file)
            }
        }
    }
}

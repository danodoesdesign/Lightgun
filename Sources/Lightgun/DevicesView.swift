import LightgunCore
import LightgunModel
import SwiftUI

enum GlobalPage: String, Identifiable, CaseIterable {
    case screen = "Screen", permissions = "Permissions", menu = "Menu Bar"
    var id: Self { self }
}

/// The saved hardware ID, not the order USB happened to connect, decides
/// which place a returning gun occupies. Spare places never open a port.
@MainActor struct DevicePlace: Identifiable {
    let id: Int
    let gun: GunSession?
    let name: String
    let colour: Int

    static func list(_ model: AppModel) -> [Self] {
        let keys = model.settings.guns.keys.sorted()
        let live = model.guns
        var profiles = Array(keys.prefix(2)).map(Optional.some)
        while profiles.count < 2 { profiles.append(nil) }
        var places = [GunSession?](repeating: nil, count: 2)
        for g in live {
            if let key = g.info?.id, let i = profiles.firstIndex(of: key), places[i] == nil { places[i] = g }
        }
        // Keep every attached device reachable even if the user previously
        // owned other guns or a port is still reporting its identity.
        for g in live where !places.contains(where: { $0 === g }) {
            let empty = places.indices.filter { places[$0] == nil }
            if let i = empty.first(where: { profiles[$0] == nil }) ?? empty.first {
                places[i] = g
            } else {
                places.append(g)
                profiles.append(g.info?.id)
            }
        }
        return places.enumerated().map { i, gun in
            let saved = profiles[i].flatMap { model.settings.guns[$0] }
            let item = gun?.info == nil ? saved : gun?.settings
            let name = item?.name ?? ""
            return Self(id: i, gun: gun, name: name.isEmpty ? "Gun \(i + 1)" : name,
                        colour: item?.colour ?? i % GunSession.colours.count)
        }
    }
}

struct SettingsView: View {
    @Bindable var model: AppModel
    var mainWindow: MainWindow? = nil
    @State var selection: USBLocation?
    @State var tab: Inspector = .general
    @State var cameraMode = false
    @State private var visible = false
    @State private var left = ModelControls(facingRight: true)
    @State private var right = ModelControls()
    @State private var cameraID: USBLocation?
    @Environment(\.modelStills) private var stills
    @Environment(\.accessibilityReduceMotion) private var reduced

    private var subtitle: String {
        if cameraMode { return "Camera" }
        switch model.guns.count {
        case 0: return "No guns connected"
        case 1: return "1 gun connected"
        default: return "\(model.guns.count) guns connected"
        }
    }

    private func select(_ gun: GunSession?) {
        withAnimation(reduced ? nil : .easeInOut(duration: 0.21)) {
            if selection == nil { tab = .general }
            selection = gun?.id
        }
    }
    private func toggleCamera() {
        if !cameraMode {
            let ready = model.guns.filter(\.canEnterBooth)
            cameraID = ready.first { $0.id == selection }?.id ?? ready.first?.id ?? selection ?? model.guns.first?.id
        }
        cameraMode.toggle()
    }

    var body: some View {
        let places = DevicePlace.list(model)
        let live = places.compactMap(\.gun)
        Group {
            if cameraMode {
                PhotoBooth(model: model, guns: live, selection: $cameraID, done: toggleCamera)
            } else {
                workspace(places, live: live)
            }
        }
        .frame(minWidth: 880, maxWidth: .infinity, minHeight: 595, maxHeight: .infinity)
        .navigationTitle(model.menu.identity.name)
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if model.simulated && !stills {
                    Button(model.demoRunning ? "Stop demo" : "Play input demo",
                           systemImage: model.demoRunning ? "stop.fill" : "play.fill") { model.toggleDemo() }
                        .disabled(!model.demoRunning && !model.canPlayDemo)
                }
                Button(cameraMode ? "Done" : "Camera", systemImage: cameraMode ? "checkmark" : "camera.fill",
                       action: toggleCamera)
                    .labelStyle(.titleAndIcon)
                    .help(cameraMode ? "Return to your guns" : "Take pictures with a gun’s camera")
                    .keyboardShortcut("k", modifiers: [.command, .shift])
                Button("Global settings", systemImage: model.needsPermission ? "exclamationmark.circle" : "gearshape") {
                    model.globalPage = model.needsPermission ? .permissions : .screen
                }
                .labelStyle(.titleAndIcon)
                .keyboardShortcut(",")
                .help("Screen marks and permissions for all guns")
            }
        }
        .sheet(item: $model.globalPage) { page in GlobalSettings(model: model, page: page) }
        .environment(\.settingsVisible, visible)
        .background {
            if let mainWindow, !stills { WindowSetUp(owner: mainWindow, visible: $visible) }
        }
        .onChange(of: mainWindow?.request, initial: true) { _, request in
            guard let request else { return }
            mainWindow?.request = nil
            guard let gun = request.resolve(in: live) else { return }
            model.globalPage = nil
            cameraMode = false
            selection = gun.id
            tab = request.section
        }
        .onChange(of: live.map(\.id)) { _, ids in
            if let selection, !ids.contains(selection) { self.selection = nil }
            if let cameraID, !ids.contains(cameraID) { self.cameraID = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            guard let window = note.object as? NSWindow, window === mainWindow?.window, !stills else { return }
            // Closing the window ends temporary photo and calibration modes.
            for gun in model.guns where gun.inBooth { gun.useBooth(false) }
            model.previewMarks(false)
            model.stopDemo()
            model.globalPage = nil
            cameraMode = false
        }
        .onDisappear { model.stopDemo(); cameraMode = false }
        .task(id: visible) {
            guard !model.simulated, visible else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                model.checkPermissions()
            }
        }
    }

    private func controls(for place: DevicePlace) -> ModelControls {
        place.id == 0 ? left : right
    }

    @ViewBuilder private func workspace(_ places: [DevicePlace], live: [GunSession]) -> some View {
        let picked = places.first { $0.gun != nil && $0.gun?.id == selection }
        let inspecting = picked != nil
        let layout = inspecting ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        HStack(spacing: 0) {
            layout {
                ForEach(places) { place in
                    DeviceSummary(place: place, controls: controls(for: place), compact: inspecting,
                                  selected: place.id == picked?.id) { select(place.gun) }
                        .overlay(alignment: inspecting ? .top : .leading) {
                            if place.id != 0 {
                                Rectangle().fill(.separator.opacity(0.58))
                                    .frame(width: inspecting ? nil : 1, height: inspecting ? 1 : nil)
                            }
                        }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.68))
            if let picked, let gun = picked.gun {
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        if live.count > 1 {
                            GunTabs(guns: live, selection: Binding(get: { gun.id }, set: { selection = $0 }))
                        } else {
                            Text(gun.displayName).font(.headline).lineLimit(1)
                            Spacer()
                        }
                        Button("Close inspector", systemImage: "xmark.circle.fill") { select(nil) }
                            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                            .font(.title2).help("Close inspector")
                    }
                    .padding(.horizontal, 18).padding(.vertical, 14)
                    GunView(gun: gun, model: model, controls: controls(for: picked), tab: $tab)
                        .id(ObjectIdentifier(gun))
                }
                .frame(width: 406)
                .background(.regularMaterial)
                .overlay(alignment: .leading) { Divider() }
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .clipped()
    }
}

struct GunTabs: View {
    let guns: [GunSession]
    @Binding var selection: USBLocation
    var body: some View {
        Picker("Gun", selection: $selection) {
            ForEach(guns) { gun in
                Text(gun.displayName).lineLimit(1).tag(gun.id)
            }
        }
        .pickerStyle(.segmented).labelsHidden()
    }
}

private struct DeviceSummary: View {
    let place: DevicePlace
    let controls: ModelControls
    let compact: Bool
    let selected: Bool
    let configure: () -> Void

    private var canConfigure: Bool { place.gun?.info != nil }
    private var active: Bool { place.gun?.modelActive == true }

    var body: some View {
        let layout = compact ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        layout {
            header
                .frame(width: compact ? 176 : nil, alignment: .leading)
                .padding(.horizontal, compact ? 18 : 24)
                .padding(.top, compact ? 0 : 23)
            DeviceStage(gun: place.gun, colour: place.colour, controls: controls,
                        facingRight: place.id == 0, compact: compact, select: canConfigure ? configure : nil)
                .padding(.horizontal, compact ? 6 : 12)
                .padding(.bottom, compact ? 0 : 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(selected ? Color.accentColor.opacity(0.045) : .clear)
        .overlay(alignment: .leading) {
            if selected {
                Capsule().fill(.tint).frame(width: 3, height: 38)
            }
        }
    }

    private var header: some View {
        let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            VStack(alignment: .leading, spacing: 4) {
                Text(place.name).font(.title2.weight(.semibold)).lineLimit(1)
                    .foregroundStyle(active ? .primary : .secondary)
                if let gun = place.gun {
                    DeviceReadout(gun: gun, controls: controls)
                } else {
                    HStack(spacing: 6) {
                        Circle().fill(.tertiary).frame(width: 7, height: 7)
                        Text("Not connected")
                    }.font(.callout).foregroundStyle(.secondary).frame(height: 18)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let gun = place.gun, canConfigure {
                @Bindable var device = gun
                HStack(spacing: 12) {
                    if !selected {
                        Button("Configure", systemImage: "slider.horizontal.3", action: configure)
                            .accessibilityLabel("Configure \(place.name)").help("Configure \(place.name)")
                    } else {
                        Text("Editing").font(.callout.weight(.medium)).foregroundStyle(.tint)
                    }
                    Toggle("On", isOn: $device.settings.on).toggleStyle(.switch).labelsHidden()
                        .controlSize(.small).accessibilityLabel("\(place.name) on")
                        .help("Turn \(place.name) on or off")
                }
            }
        }
    }
}

struct GlobalSettings: View {
    let model: AppModel
    @State var page: GlobalPage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Global settings").font(.title2.weight(.semibold))
                    Text("Applies to both guns").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Global settings", selection: $page) {
                    ForEach(GlobalPage.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }.padding(20)
            Divider()
            Group {
                switch page {
                case .screen: ScreenView(model: model)
                case .permissions: PermissionsView(model: model)
                case .menu:
                    ScrollView {
                        MenuOptions(menu: model.menu, inWindow: true)
                            .frame(maxWidth: 384).padding(24)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            Divider()
            HStack {
                if page == .screen {
                    Button("Use small marks") { model.useSmallMarks() }
                        .help("Use six edge dots at 70% size, shown only when needed")
                    if !model.simulated && (model.settings.showMarks == .whenNeeded || !model.guns.contains(where: \.aims)) {
                        Button(model.previewingMarks ? "End preview" : "Preview for 5 seconds") {
                            model.previewMarks(!model.previewingMarks)
                        }
                        .disabled(model.settings.marks == .none || model.trial != nil)
                        .help("Temporarily show the marks at actual size on the selected screens")
                    }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }.padding(.horizontal, 20).padding(.vertical, 14)
        }
        .frame(width: 620, height: 604)
        .onChange(of: page) { _, _ in model.previewMarks(false) }
        .onDisappear { model.previewMarks(false) }
    }
}

import BarKit
import LightgunCore
import LightgunModel
import SwiftUI

/// Use the same two saved positions as the main window. One connected
/// device gets the full width. With neither, show both inactive models.
@MainActor struct MenuDevices {
    let first: DevicePlace
    let second: DevicePlace
    let state: DeviceShelfState

    init(_ model: AppModel) {
        let places = DevicePlace.list(model)
        first = places[0]
        second = places[1]
        state = DeviceShelfState(primary: first.gun != nil, secondary: second.gun != nil)
    }

    var editable: [DevicePlace] { [first, second].filter { $0.gun?.info != nil } }

    /// A long custom name must never squeeze its neighbour out of the picker.
    func label(for place: DevicePlace) -> String {
        let name = place.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard first.name != second.name, !name.isEmpty, !name.contains(where: \.isNewline),
              name.count <= 12 else { return "Gun \(place.id + 1)" }
        return name
    }

    func selected(_ preferred: Int) -> DevicePlace? {
        editable.first { $0.id == preferred } ?? editable.first
    }
}

struct GunShelf: View {
    let devices: MenuDevices
    let configure: (GunSession, Inspector) -> Void

    var body: some View {
        DeviceShelf(devices.state == .empty ? .both : devices.state) {
            MenuGun(place: devices.first, configure: configure)
        } secondary: {
            MenuGun(place: devices.second, configure: configure)
        }
        .padding(.horizontal, MenuTheme.Metrics.contentInset)
    }
}

private struct MenuGun: View {
    let place: DevicePlace
    let configure: (GunSession, Inspector) -> Void
    @State private var controls: ModelControls

    init(place: DevicePlace, configure: @escaping (GunSession, Inspector) -> Void) {
        self.place = place
        self.configure = configure
        _controls = State(initialValue: ModelControls(facingRight: place.id == 0, elevation: .pi / 10))
    }

    // Keep tracking frames out of the menu's layout and observation graph.
    private var status: String {
        guard let gun = place.gun else { return "Not connected" }
        switch gun.state {
        case .connecting: return "Connecting…"
        case .failed: return "Connection failed"
        case .settingUp where gun.info == nil: return "Setting up…"
        default:
            if !gun.settings.on { return "Off" }
            if gun.inBooth { return "Camera mode" }
            if gun.settings.mode != .controller {
                if gun.cameraName == nil { return "No camera" }
                if gun.cameraProblem != nil || gun.exposureProblem != nil { return "Check camera" }
                if !gun.cameraRunning { return "Camera unavailable" }
            }
            return gun.settings.mode.title
        }
    }

    private var fullName: String {
        guard let info = place.gun?.info else { return "Sinden Lightgun" }
        return "Sinden Lightgun · \(info.firmware)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MenuTheme.Metrics.sectionSpacing) {
            DeviceHeading(place.name, fullName: fullName, status: status) {
                if let gun = place.gun, gun.info != nil {
                    @Bindable var gun = gun
                    Toggle("\(place.name) on", isOn: $gun.settings.on)
                        .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                        .help("Turn \(place.name) on or off")
                    Menu {
                        Button("Configure \(place.name)…") { configure(gun, .general) }
                        Button("Buttons…") { configure(gun, .buttons) }
                        Button("Crosshair…") { configure(gun, .crosshair) }
                        Button("Camera…") { configure(gun, .camera) }
                        if gun.settings.kickOn {
                            Divider()
                            Button("Turn the kick off") { gun.settings.kickOn = false }
                        }
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 20, height: 20, alignment: .trailing)
                            .contentShape(.rect)
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("Options for \(place.name)")
                    .help("Options for \(place.name)")
                }
            }
            GridSection {
                DeviceStage(gun: place.gun, colour: place.colour, controls: controls, facingRight: place.id == 0,
                            showsBackdrop: false, select: select)
            }
            .overlay(alignment: .topTrailing) {
                if let gun = place.gun, gun.modelActive {
                    PressBadge(gun: gun, controls: controls)
                        .id(ObjectIdentifier(gun))
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private var select: (() -> Void)? {
        guard let gun = place.gun, gun.info != nil else { return nil }
        return { configure(gun, .general) }
    }
}

/// Real presses win over a local preview. Keep a short tap readable only
/// inside this device's well, including a down/up between two UI updates.
private struct PressBadge: View {
    let gun: GunSession
    let controls: ModelControls
    @State private var recent: [GunButton] = []
    @Environment(\.modelStills) private var stills

    var body: some View {
        let held = GunButton.display.filter(gun.down.contains)
        let buttons = held.isEmpty ? recent : held
        ZStack {
            if let first = buttons.first {
                let label = buttons.count == 1 ? first.title : "\(first.title) +\(buttons.count - 1)"
                DevicePressBadge(label).accessibilityLabel(buttons.map(\.title).joined(separator: " + "))
            } else if let preview = controls.preview {
                DevicePressBadge(preview.title)
            }
        }
        .onChange(of: gun.inputs) { old, new in
            guard !stills else { return }
            let pressed = new.pressed(since: old)
            if !pressed.isEmpty { recent = pressed }
        }
        .task(id: recent) {
            guard !recent.isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            recent = []
        }
    }
}

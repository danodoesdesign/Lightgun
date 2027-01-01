import LightgunCore
import LightgunModel
import SwiftUI

enum Inspector: String, CaseIterable, Identifiable {
    case general = "General", buttons = "Buttons", crosshair = "Crosshair", aim = "Aim", camera = "Camera", kick = "Kick"
    var id: Self { self }
    var icon: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .buttons: "button.horizontal"
        case .crosshair: "viewfinder"
        case .aim: "scope"
        case .camera: "camera"
        case .kick: "bolt"
        }
    }
}

/// The right-hand inspector shares the stage's controls. Preview a button
/// here and the same model lights up, without touching the real gun.
struct GunView: View {
    @Bindable var gun: GunSession
    let model: AppModel
    let controls: ModelControls
    @Binding var tab: Inspector
    @State private var askKick = false
    @FocusState private var editingName: Bool

    private var photos: Bool { gun.settings.mode.takesPhotos }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(Inspector.allCases) { section in
                    Button { tab = section } label: {
                        VStack(spacing: 5) {
                            Image(systemName: section.icon).font(.system(size: 15, weight: .medium)).frame(height: 19)
                            Text(section.rawValue).font(.caption).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .foregroundStyle(section == tab ? Color.accentColor : .secondary)
                        .background(section == tab ? Color.accentColor.opacity(0.11) : .clear, in: .rect(cornerRadius: 9))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain).accessibilityLabel(section.rawValue)
                    .accessibilityAddTraits(section == tab ? .isSelected : [])
                    .help(section.rawValue)
                }
            }
            .padding(.horizontal, 12).padding(.bottom, 12)
            Divider()
            Form {
                switch tab {
                case .general: general
                case .buttons: buttons
                case .crosshair: CrosshairView(gun: gun)
                case .aim:
                    if photos {
                        Section { Note("Switch to an aiming mode in General to line up the sights.") }
                    } else { aim }
                case .camera: camera
                case .kick: kick
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .id(tab)
        }
        .onChange(of: gun.settings.mode) { _, _ in editingName = false }
        .confirmationDialog("Turn on the kick?", isPresented: $askKick) {
            Button("Turn on") { gun.settings.kickOn = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The gun will jolt when you press a button that’s set to kick, starting with the next press. Hold it firmly.")
        }
    }

    @ViewBuilder private var general: some View {
        Section {
            HStack(spacing: 7) {
                Text("Name")
                TextField("Name", text: $gun.settings.name)
                    .labelsHidden().textFieldStyle(.plain).multilineTextAlignment(.trailing)
                    .focused($editingName).onSubmit { editingName = false }
                Button(editingName ? "Finish renaming" : "Rename gun",
                       systemImage: editingName ? "checkmark" : "pencil") { editingName.toggle() }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                    .help(editingName ? "Finish renaming" : "Rename gun")
            }
            ColourRow(gun: gun)
            ModePicker(gun: gun)
        } footer: { Note(modeNote) }
        Section {
            Button { tab = .crosshair } label: {
                HStack {
                    Text("Crosshair")
                    Spacer()
                    Text(gun.crosshair.title).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }.contentShape(.rect)
            }.buttonStyle(.plain)
            Button { tab = .buttons } label: {
                HStack {
                    Text("Trigger")
                    Spacer()
                    Text(gun.settings.current[.trigger].action.title).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }.contentShape(.rect)
            }.buttonStyle(.plain)
        }
        if gun.settings.mode.clicksFromApp, !model.simulated, !model.granted.contains(.shortcuts) {
            Section {
                LabeledContent("Clicking needs permission") {
                    Button("Permissions…") { model.globalPage = .permissions }
                }
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        Section {
            ForEach(GunButton.display) { b in
                ButtonRow(title: b.title, setting: $gun.settings.current[b], kickOn: gun.settings.kickOn,
                          takesPhotos: photos, button: b, gun: gun, controls: controls)
            }
        } footer: {
            if gun.settings.kickOn {
                Note("Tick Kick beside any button you want to feel.")
            }
        }
        if !photos { Section { ReloadRow(gun: gun) } }
        Section {
            if let learner = gun.learner {
                LearnRow(learner: learner) { gun.learnButtons(false) }
            } else {
                LabeledContent {
                    Button("Press each button…") { gun.learnButtons(true) }
                } label: {
                    Text("Wrong button?")
                    Text("Some guns report their buttons in another order.")
                }
            }
        }
        if gun.settings.mode.clicksFromApp, gun.crosshair == .none {
            Section {
                Button("Choose a crosshair…", systemImage: "viewfinder") { tab = .crosshair }
            }
        }
    }

    @ViewBuilder private var aim: some View {
        Section {
            LabeledContent {
                if gun.sighting != nil { Button("Cancel") { gun.lineUpSights(false) } }
                else { Button("Line up…") { gun.lineUpSights(true) }.disabled(!gun.canLineUp) }
            } label: {
                Text("Line up the sights")
                Text(gun.sightResult ?? "Shoot a target on the screen three times, looking down the sights.")
            }
            SightRow(title: "Up and down", low: "Down", high: "Up",
                     value: Binding(get: { -gun.settings.sightY }, set: { gun.settings.sightY = -$0 }))
            SightRow(title: "Left and right", low: "Left", high: "Right", value: $gun.settings.sightX)
            if gun.settings.sightX != 0 || gun.settings.sightY != 0 {
                Button("Back to where the camera points") { gun.settings.sightX = 0; gun.settings.sightY = 0 }
            }
        } footer: { Note("Moves the pointer to where you see it down the sights. Set this from where you usually stand.") }
        Section {
            Picker("Smooth movement", selection: $gun.settings.smoothing) {
                ForEach(Smoothing.allCases) { Text($0.title).tag($0) }
            }
            .labelsHidden().pickerStyle(.segmented)
        } header: { Text("Smooth movement") } footer: {
            Note("Steadies a shaky hand. More makes the pointer trail a little behind.")
        }
        Section {
            Slider(value: $gun.settings.edgeX, in: 0.85...1.0) { Text("Left and right edges") }
                minimumValueLabel: { Text("In") } maximumValueLabel: { Text("Out") }
            Slider(value: $gun.settings.edgeY, in: 0.85...1.0) { Text("Top and bottom edges") }
                minimumValueLabel: { Text("In") } maximumValueLabel: { Text("Out") }
        } header: { Text("Edges") } footer: {
            Note("If the pointer is right in the middle but runs ahead near the edges, move these in.")
        }
    }

    @ViewBuilder private var camera: some View {
        Section {
            CameraPictureView(gun: gun)
            if photos {
                PhotoExposureControls(gun: gun, compact: true)
                PhotosRow(gun: gun, model: model)
            } else { CameraView(gun: gun, model: model) }
        } footer: {
            if photos {
                Note("Pictures are 640 by 480, the most the gun’s camera gives. They’re saved on this Mac, in the Lightgun folder in Pictures.")
            }
        }
        Section("Device") {
            if let i = gun.info { LabeledContent("Firmware", value: i.firmware) }
            if let c = gun.cameraName { LabeledContent("Camera", value: c) }
        }
    }

    @ViewBuilder private var kick: some View {
        Section {
            Toggle(isOn: Binding(get: { gun.settings.kickOn }, set: { if $0 { askKick = true } else { gun.settings.kickOn = false } })) {
                Text("Kick")
                Text("Always starts off when a gun connects.")
            }
            Slider(value: $gun.settings.kickStrength, in: 10...100) { Text("Strength") }
                .disabled(!gun.settings.kickOn)
            Toggle("Keep kicking while the trigger is held", isOn: $gun.settings.kickRepeat)
                .disabled(!gun.settings.kickOn)
        }
        Section("Buttons that kick") {
            ForEach(GunButton.display) { b in
                Toggle(b.title, isOn: $gun.settings.current[b].kick)
                    .disabled(!gun.settings.kickOn)
            }
            if !photos, gun.settings.current.reload != nil {
                Toggle("Off-screen trigger", isOn: Binding(
                    get: { gun.settings.current.reload?.kick ?? false },
                    set: { gun.settings.current.reload?.kick = $0 }
                )).disabled(!gun.settings.kickOn)
            }
        }
    }

    private var modeNote: String {
        if !gun.settings.on {
            return "Off leaves the pointer and the keyboard alone. Press \(GlobalKey.title) at any time to turn every gun off or on."
        }
        switch gun.settings.mode {
        case .aim: return "The pointer follows your aim. Each mode has its own buttons."
        case .pointerOnClick:
            return "The crosshair follows your aim. Click to move the pointer there or hold to drag. The pointer stays hidden until you move the mouse."
        case .controller: return "The pointer is left alone, and the buttons act as shortcuts. Each mode has its own buttons."
        case .photos: return "The gun works as a camera, and the pointer is left alone. What it sees shows in a corner of the screen. Each mode has its own buttons."
        }
    }
}

struct ColourRow: View {
    @Bindable var gun: GunSession
    static let names = ["Blue", "Red", "Green", "Orange", "Purple", "Yellow"]
    var body: some View {
        HStack {
            Text("Colour")
            Spacer(minLength: 6)
            HStack(spacing: 6) {
                ForEach(Self.names.indices, id: \.self) { i in
                    let name = Self.names[i], chosen = gun.settings.colour == i
                    Button { gun.settings.colour = i } label: {
                        Circle().fill(Color(nsColor: GunSession.colour(i))).padding(3)
                            .overlay { if chosen { Circle().strokeBorder(.primary.opacity(0.8), lineWidth: 1.4) } }
                            .frame(width: 22, height: 22).contentShape(.rect)
                    }
                    .buttonStyle(.plain).help(name).accessibilityLabel(name)
                    .accessibilityAddTraits(chosen ? .isSelected : [])
                }
            }
        }
    }
}

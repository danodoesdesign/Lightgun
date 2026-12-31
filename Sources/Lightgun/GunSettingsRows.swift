import LightgunCore
import LightgunModel
import SwiftUI

/// A slider with a small step either way.
struct SightRow: View {
    let title: String, low: String, high: String
    @Binding var value: Double
    private static let range = -GunSettings.sightRange...GunSettings.sightRange
    var body: some View {
        LabeledContent(title) {
            Slider(value: $value, in: Self.range) { Text(title) } minimumValueLabel: { Text(low) } maximumValueLabel: { Text(high) }.labelsHidden()
            Stepper(title, value: $value, in: Self.range, step: 0.0025).labelsHidden()
        }
    }
}

struct ButtonRow: View {
    let title: String
    @Binding var setting: ButtonSetting
    let kickOn: Bool
    var takesPhotos = false
    var button: GunButton?
    var gun: GunSession?
    var controls: ModelControls?

    var body: some View {
        HStack(spacing: 7) {
            if let button, let gun, let controls {
                let pressed = gun.down.contains(button) || button == controls.preview
                let pointed = controls.hovered == button
                Button { controls.tryButton(button) } label: {
                    HStack(spacing: 7) {
                        Circle().fill(pressed ? Color.orange : pointed ? .accentColor : .secondary.opacity(0.24))
                            .frame(width: 7, height: 7)
                        Text(title).fontWeight(pressed ? .semibold : .regular)
                    }.contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("Preview \(title) on the model")
                .accessibilityLabel("Preview \(title)")
                .accessibilityValue(pressed ? "Pressed" : "Released")
            } else { Text(title) }
            Spacer(minLength: 0)
            ActionPicker(title: title, action: $setting.action, takesPhotos: takesPhotos)
            if kickOn {
                Toggle("Kick", isOn: $setting.kick).toggleStyle(.checkbox).accessibilityLabel("\(title) kicks")
            }
        }
        .frame(minHeight: 23)
    }
}

struct ReloadRow: View {
    @Bindable var gun: GunSession
    var body: some View {
        let on = Binding(get: { gun.settings.current.reload != nil }, set: { gun.settings.current.reload = $0 ? ButtonSetting(.key(KeyStroke(15))) : nil })
        Toggle(isOn: on) { Text("Reload"); Text("Aim off the screen and pull the trigger.") }
        if gun.settings.current.reload != nil {
            ButtonRow(title: "Off-screen trigger", setting: Binding(get: { gun.settings.current.reload ?? ButtonSetting(.nothing) }, set: { gun.settings.current.reload = $0 }), kickOn: gun.settings.kickOn)
        }
    }
}

struct LearnRow: View {
    let learner: ButtonLearner
    let cancel: () -> Void
    var body: some View {
        LabeledContent {
            Button("Cancel", action: cancel)
        } label: {
            Text("Press and let go: \(learner.next?.title ?? "")").bold()
            Text("\(learner.slots.count) of 10. The buttons do nothing else for now.")
        }
    }
}

/// A menu of actions, with a way to press the shortcut you want.
struct ActionPicker: View {
    let title: String
    @Binding var action: ButtonAction
    var takesPhotos = false
    var fillsWidth = false
    @State private var listening = false
    @State private var monitor: Any?

    var body: some View {
        Group {
            if listening {
                Button("Press a key…") { stop() }.help("Click to cancel")
                    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
            } else {
                Menu {
                    if takesPhotos { Button("Take a picture") { action = .photo } }
                    Button("Key or shortcut…") { listen() }
                    Divider()
                    Button("Left click") { action = .click(.left) }
                    Button("Right click") { action = .click(.right) }
                    Button("Middle click") { action = .click(.middle) }
                    Divider()
                    Button("Nothing") { action = .nothing }
                } label: {
                    Text(action.title).frame(maxWidth: fillsWidth ? .infinity : nil, alignment: .leading)
                }
                .accessibilityLabel("\(title): \(action.title)")
            }
        }
        .frame(minWidth: 113, idealWidth: 143, maxWidth: 155).onDisappear(perform: stop)
    }
    private func listen() {
        guard let window = NSApp.keyWindow else { return }
        listening = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] e in
            // A hidden menu must never bind the next keystroke in the main window.
            guard let window, window.isVisible, window.isKeyWindow, e.window === window else {
                stop()
                return e
            }
            var m: Modifiers = []
            if e.modifierFlags.contains(.control) { m.insert(.control) }
            if e.modifierFlags.contains(.option) { m.insert(.option) }
            if e.modifierFlags.contains(.shift) { m.insert(.shift) }
            if e.modifierFlags.contains(.command) { m.insert(.command) }
            let new = ButtonAction.key(KeyStroke(e.keyCode, m)); action = new; stop()
            if new.needsApp, !LightgunIdentity.isPreview, !Permission.shortcuts.isGranted { explain(new) }
            return nil
        }
    }
    private func stop() { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil; listening = false }
    /// The gun can't type this one, so the app has to, and macOS wants permission for that.
    private func explain(_ a: ButtonAction) {
        let alert = NSAlert(); alert.messageText = "\(a.title) needs one more permission"
        alert.informativeText = Permission.shortcuts.reason + " Until you allow it, this button does nothing."
        alert.addButton(withTitle: "Continue"); alert.addButton(withTitle: "Not now")
        if alert.runModal() == .alertFirstButtonReturn { Task { if await !Permission.shortcuts.request() { NSWorkspace.shared.open(Permission.shortcuts.settingsURL) } } }
    }
}

/// What the gun's camera sees now, with the screen outlined in it.
struct CameraPictureView: View {
    let gun: GunSession
    @Environment(\.settingsVisible) private var visible
    @Environment(\.modelStills) private var stills
    @State private var watching = false

    private func watch(_ value: Bool) {
        guard value != watching else { return }
        watching = value
        gun.watch(value)
    }
    var body: some View {
        ZStack {
            Rectangle().fill(.black)
            if let p = gun.picture {
                Image(decorative: p, scale: 1).resizable()
                if !gun.takesPhotos { Canvas { c, size in
                    let s = size.width / 640, r = gun.pictureReading
                    if r.corners.count == 4 {
                        var path = Path(); path.addLines(r.corners.map { CGPoint(x: $0.x * s, y: $0.y * s) }); path.closeSubpath()
                        c.stroke(path, with: .color(r.trusted ? .green : .orange), lineWidth: 2)
                    }
                    var cross = Path(); let m = CGPoint(x: size.width * (0.5 + gun.bore.x), y: size.height * (0.5 + gun.bore.y))
                    cross.move(to: .init(x: m.x - 9, y: m.y)); cross.addLine(to: .init(x: m.x + 9, y: m.y)); cross.move(to: .init(x: m.x, y: m.y - 9)); cross.addLine(to: .init(x: m.x, y: m.y + 9))
                    c.stroke(cross, with: .color(Color(nsColor: gun.colour)), lineWidth: 2)
                } }
            } else { Text(gun.cameraRunning ? "Waiting for the camera…" : gun.settings.on ? "No camera picture" : "The camera is off").foregroundStyle(.white.opacity(0.7)) }
        }
        .aspectRatio(4 / 3, contentMode: .fit).frame(maxWidth: 400).clipShape(.rect(cornerRadius: 8)).frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore).accessibilityLabel("Camera picture. \(gun.status)")
        .onChange(of: visible || stills, initial: true) { _, active in watch(active) }
        .onDisappear { watch(false) }
    }
}

struct PhotosRow: View {
    let gun: GunSession
    let model: AppModel
    var body: some View {
        LabeledContent {
            HStack(spacing: 10) {
                if let p = gun.lastPhoto { Image(decorative: p.image, scale: 1).resizable().frame(width: 64, height: 48).clipShape(.rect(cornerRadius: 5)) }
                Button("Show in Finder") { model.showPictures(gun.lastPhoto?.file) }
            }
        } label: { Text("Last picture"); Text(gun.lastPhoto.map { $0.file.deletingPathExtension().lastPathComponent } ?? "None yet. Pull the trigger to take one.") }
    }
}

struct CameraView: View {
    @Bindable var gun: GunSession
    let model: AppModel
    static let exposures = [(39, "Short, 3.9 ms"), (83, "Normal, 8.3 ms"), (120, "Long, 12 ms"), (167, "Longest, 16.7 ms")]
    var body: some View {
        LabeledContent("Match", value: gun.reading.state == .lost ? (gun.cameraRunning && gun.seesOnlyBlack ? "The camera sees only black. Aim at the screen" : "Screen not found") : "\(Int(gun.reading.score * 100))%, \(Int(gun.rate.rounded())) pictures a second")
        Picker(selection: Binding(get: { gun.settings.autoExposure ? 0 : gun.settings.exposure }, set: { gun.settings.autoExposure = $0 == 0; if $0 > 0 { gun.settings.exposure = $0 } })) {
            Text("Automatic").tag(0)
            ForEach(Self.exposures, id: \.0) { Text($0.1).tag($0.0) }
        } label: { Text("Exposure"); if gun.settings.autoExposure { Text("\(GunSession.ms(gun.exposure)) now. It gets shorter on a bright screen and longer on a dark one.") } }
        LabeledContent {
            if let t = gun.test { ProgressView(value: t.progress).frame(width: 90); Button("Stop") { gun.endTest() } }
            else { Button("Try them all") { gun.startTest() }.disabled(!gun.cameraRunning || gun.sighting != nil) }
        } label: {
            Text("Find what works best")
            Text(gun.test?.current.map { "Trying \($0.marks == .none ? "nothing drawn" : $0.marks.title.lowercased()) at \(GunSession.ms($0.exposure)). Keep aiming at the middle of the screen." }
                ?? gun.testResult ?? "Aim at the middle of the screen for \(FindingTest.seconds) seconds. It tries each kind of mark at three exposures.")
        }
        if let t = gun.tested { TestResults(test: t, chosen: .init(model.settings.marks, gun.exposure)) { gun.use($0) } }
        LabeledContent {
            if let left = gun.recordingLeft { Text("\(left) seconds left").monospacedDigit() }
            else { Button("Record 30 seconds") { gun.record() }.disabled(!gun.cameraRunning) }
        } label: { Text("Record a test"); Text(gun.recordingResult ?? "Saves what the camera sees and what’s on your screen, on this Mac only.") }
    }
}

/// How often each way found the screen. Choose one to use it.
struct TestResults: View {
    let test: FindingTest, chosen: FindingTest.Way
    let use: (FindingTest.Way) -> Void
    var body: some View {
        Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 4) {
            GridRow {
                Text("Found the screen").frame(maxWidth: .infinity, alignment: .leading)
                ForEach(FindingTest.exposures, id: \.self) { Text(GunSession.ms($0)).frame(minWidth: 46, idealWidth: 58) }
            }
            .font(.callout).foregroundStyle(.secondary)
            ForEach(ScreenMarks.allCases) { m in
                GridRow {
                    Text(m.title).frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(FindingTest.exposures, id: \.self) { e in
                        let way = FindingTest.Way(m, e), share = Int(((test.results[way]?.found ?? 0) * 100).rounded())
                        Button { use(way) } label: {
                            Text("\(share)%").monospacedDigit().fontWeight(way == chosen ? .semibold : .regular).frame(minWidth: 46, idealWidth: 58).padding(.vertical, 3)
                                .background(way == chosen ? Color.accentColor.opacity(0.18) : .clear, in: .rect(cornerRadius: 6)).contentShape(.rect)
                        }
                        .buttonStyle(.plain).accessibilityLabel("\(m.title) at \(GunSession.ms(e)), \(share)%").accessibilityAddTraits(way == chosen ? .isSelected : [])
                    }
                }
            }
        }
    }
}

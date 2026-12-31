import LightgunCore
import LightgunModel
import SwiftUI

extension EnvironmentValues {
    /// NSHostingView's bitmap capture does not include Metal layers. For
    /// offscreen previews, ask the same renderer for a still.
    @Entry var modelStills = false
    /// Custom poses for the offscreen, simulated preview renderer only.
    @Entry var stillPoses: [Int: ModelPose] = [:]
    @Entry var settingsVisible = false
}

/// An independent, interactive stage. Only this view and the readouts
/// subscribe to button edges. Neither observes the camera feed.
struct DeviceStage: View {
    let gun: GunSession?
    let colour: Int
    let controls: ModelControls
    var facingRight = false
    var compact = false
    var showsBackdrop = true

    var select: (() -> Void)?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.modelStills) private var stills

    private var active: Bool { gun?.modelActive == true }

    var body: some View {
        ZStack {
            if showsBackdrop { StageBackdrop(compact: compact) }
            if controls.unavailable {
                ContentUnavailableView("3D view unavailable", systemImage: "cube.transparent")
            } else if stills {
                StillModel(inputs: active ? gun?.inputs ?? GunInputs() : GunInputs(),
                           preview: active ? controls.preview : nil, colour: colour,
                           facingRight: facingRight, dark: scheme == .dark, active: active, elevation: controls.elevation)
                    .opacity(active ? 1 : 0.57)
            } else {
                GunModelView(inputs: gun?.inputs ?? GunInputs(), colour: colour, controls: controls,
                             active: active, select: select)
                    .id(active)
                    .opacity(active ? 1 : 0.57)
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isImage)
                    .accessibilityLabel("3D view of \(gun?.settings.name ?? "Sinden Lightgun")")
                    .accessibilityValue(active ? gun?.inputs.description ?? "" : gun?.status ?? "Not connected")
                    .accessibilityHint(active ? "Drag or use the arrow keys to rotate. Click a control to preview it." : "")
                    .accessibilityActions {
                        if let select { Button("Configure gun") { select() } }
                        if active {
                            Button("Show left side") { controls.face(right: false) }
                            Button("Show right side") { controls.face(right: true) }
                            ForEach(GunButton.display) { b in
                                Button("Preview \(b.title)") { controls.tryButton(b) }
                            }
                        }
                    }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: active) { _, _ in controls.playing = true }
    }
}

private struct StageBackdrop: View {
    let compact: Bool
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        ZStack(alignment: .bottom) {
            Canvas { c, size in
                let pitch: CGFloat = compact ? 13 : 17
                let w = Int(size.width / pitch / 2), h = Int(size.height / pitch / 2)
                var dots = Path()
                for i in -w...w {
                    for j in -h...h {
                        dots.addEllipse(in: CGRect(x: size.width/2 + CGFloat(i)*pitch - 0.72,
                                                  y: size.height/2 + CGFloat(j)*pitch - 0.72,
                                                  width: 1.44, height: 1.44))
                    }
                }
                c.fill(dots, with: .color(.primary.opacity(scheme == .dark ? 0.17 : 0.115)))
            }
            .mask(Rectangle().fill(.radialGradient(colors: [.black, .black.opacity(0.8), .clear], center: .center,
                                                    startRadius: 20, endRadius: compact ? 165 : 264)))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct StillModel: View {
    @Environment(\.stillPoses) private var poses
    let inputs: GunInputs
    let preview: GunButton?
    let colour: Int
    let facingRight: Bool
    let dark: Bool
    let active: Bool
    let elevation: Float

    var body: some View {
        GeometryReader { geo in
            let held = inputs.held.union([preview].compactMap { $0 })
            let pose = poses[colour] ?? ModelPose(orientation: facingRight ? ModelPose.reverse : ModelPose.home, held: held)
            if let picture = ModelRenderer.shared?.still(pose: pose.raised(by: elevation), colour: colour, dark: dark, active: active,
                                                        width: Int(geo.size.width*2), height: Int(geo.size.height*2)) {
                Image(decorative: picture, scale: 2).resizable()
            }
        }
    }
}

/// Use the same line for status and input, so no control or help strip
/// displaces the model or resizes it while a gun is in use.
struct DeviceReadout: View {
    let gun: GunSession
    let controls: ModelControls

    private var label: String? {
        guard gun.modelActive else { return nil }
        if !gun.down.isEmpty { return gun.inputs.description }
        if let button = controls.preview { return "\(button.title) preview" }
        return controls.hovered?.title
    }

    var body: some View {
        Group {
            if let label {
                HStack(spacing: 6) {
                    Circle().fill(gun.down.isEmpty && controls.preview == nil ? Color.accentColor : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(label).font(.callout.weight(.medium)).help(label)
                }
            } else { DeviceStatus(gun: gun) }
        }
        .lineLimit(1)
        .frame(height: 18, alignment: .leading)
    }
}

struct DeviceStatus: View {
    let gun: GunSession
    private var tone: Color {
        switch gun.state {
        case .failed: return .red
        case .ready:
            if !gun.settings.on { return .secondary }
            if gun.cameraProblem != nil || gun.exposureProblem != nil || gun.camera == nil { return .orange }
            if gun.settings.mode.aims && (!gun.cameraRunning || !gun.reading.trusted) { return .orange }
            return .green
        default: return .orange
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(tone).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(gun.status).foregroundStyle(.secondary).help(gun.status)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

struct ModePicker: View {
    @Bindable var gun: GunSession
    var body: some View {
        Picker("Mode", selection: $gun.settings.mode) {
            ForEach(GunMode.allCases) { Text($0.title).tag($0) }
        }.pickerStyle(.menu)
    }
}

import LightgunCore
import SwiftUI

/// The toolbar camera and the persistent Take pictures mode share one
/// photo setting on this gun. Dragging the slider leaves Auto in one step.
struct PhotoExposureControls: View {
    let gun: GunSession
    var compact = false

    private var automatic: Binding<Bool> {
        Binding(get: { gun.settings.photoExposure == nil }, set: { enabled in
            gun.settings.photoExposure = enabled ? nil : PhotoExposure.bounded(gun.exposure)
        })
    }

    private var shutter: Binding<Double> {
        Binding(get: { Double(PhotoExposure.bounded(gun.exposure)) }, set: { value in
            gun.settings.photoExposure = PhotoExposure.bounded(Int(value.rounded()))
        })
    }

    private var rate: some View {
        Text(gun.rate > 0 ? "\(Int(gun.rate.rounded())) fps" : "— fps")
            .foregroundStyle(.secondary).monospacedDigit().frame(minWidth: 45, alignment: .trailing)
            .accessibilityLabel("Camera frame rate")
            .accessibilityValue(gun.rate > 0 ? "\(Int(gun.rate.rounded())) frames per second" : "Measuring")
            .help("Frames per second received from this camera")
    }

    private var mode: some View {
        Picker("Exposure", selection: automatic) {
            Text("Auto").tag(true)
            Text("Manual").tag(false)
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .frame(width: 132)
        .help("Choose Auto to follow the light, or Manual to hold a shutter time")
    }

    private var slider: some View {
        let limits = PhotoExposure.range
        return HStack(spacing: 8) {
            Image(systemName: "sun.min.fill").accessibilityHidden(true)
            Slider(value: shutter, in: Double(limits.lowerBound)...Double(limits.upperBound)) {
                Text("Photo exposure")
            }
            .labelsHidden()
            .accessibilityValue(GunSession.ms(gun.exposure))
            .help("Drag for manual exposure. Shorter times reduce motion blur.")
            Image(systemName: "sun.max.fill").accessibilityHidden(true)
            Text(GunSession.ms(gun.exposure))
                .monospacedDigit().frame(minWidth: 55, alignment: .trailing)
        }
    }

    var body: some View {
        Group {
            if gun.usingCameraAuto || gun.exposureProblem != nil {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(gun.usingCameraAuto ? "Camera controls exposure" : "Exposure unavailable")
                        Button("Retry") { gun.resetExposure() }
                        rate
                    }
                    if let problem = gun.exposureProblem { Text(problem).font(.callout).foregroundStyle(.secondary) }
                }
            } else if compact {
                VStack(spacing: 8) {
                    HStack {
                        Text("Exposure")
                        mode
                        Spacer()
                        rate
                    }
                    slider
                }
            } else {
                HStack(spacing: 14) {
                    Text("Exposure")
                    mode
                    slider.frame(width: 282)
                    Divider().frame(height: 14)
                    rate
                }
            }
        }
        .disabled(!gun.cameraRunning)
        .controlSize(compact ? .small : .regular)
    }
}

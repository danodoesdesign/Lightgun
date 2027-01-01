import LightgunCore
import SwiftUI

/// A temporary view of a single USB camera. Switching guns or closing the
/// window restores the previous mode and releases any pending shutter.
struct PhotoBooth: View {
    let model: AppModel
    let guns: [GunSession]
    @Binding var selection: USBLocation?
    let done: () -> Void

    private var current: GunSession? {
        guns.first { $0.id == selection } ?? guns.first(where: \.canEnterBooth) ?? guns.first
    }

    var body: some View {
        VStack(spacing: 14) {
            if let gun = current {
                if guns.count > 1 {
                    GunTabs(guns: guns, selection: Binding(get: { gun.id }, set: { selection = $0 }))
                        .frame(maxWidth: 336)
                } else { Text(gun.displayName).font(.headline) }
                if gun.canEnterBooth {
                    CameraStage(gun: gun, model: model)
                        .id(ObjectIdentifier(gun))
                } else {
                    CameraUnavailable(gun: gun, model: model)
                }
            } else {
                ContentUnavailableView("No camera connected", systemImage: "camera",
                                       description: Text("Plug in a lightgun to use its camera."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 24).padding(.vertical, 18)
        .background(Color(white: 0.105))
        .environment(\.colorScheme, .dark)
        .onExitCommand(perform: done)
    }
}

private struct CameraUnavailable: View {
    @Bindable var gun: GunSession
    let model: AppModel
    var body: some View {
        ContentUnavailableView {
            Label("Camera unavailable", systemImage: "camera")
        } description: {
            if !gun.settings.on {
                Text("\(gun.displayName) is off.")
            } else if gun.sighting != nil || gun.learner != nil || gun.recordingLeft != nil || gun.test != nil {
                Text("Finish the current setup or recording before taking pictures.")
            } else { Text(gun.status) }
        } actions: {
            if !gun.settings.on, gun.info != nil {
                Button("Turn on \(gun.displayName)") { gun.settings.on = true }
            } else if !model.simulated && !model.granted.contains(.camera) {
                Button("Review permissions…") { model.globalPage = .permissions }
            }
        }
    }
}

/// Only this view observes the live image. Metering, controls and thumbnails
/// change at their own pace, even when the camera delivers 60 fps.
private struct CameraImage: View {
    let gun: GunSession
    let review: GunSession.Photo?
    let mirror: Bool

    var body: some View {
        if let picture = review?.image ?? gun.still ?? gun.picture {
            Image(decorative: picture, scale: 1)
                .resizable().scaledToFit()
                .scaleEffect(x: mirror && review == nil ? -1 : 1, y: 1)
                .accessibilityLabel(review == nil ? "Live camera" : "Saved picture")
        } else {
            ProgressView("Starting camera…").colorScheme(.dark)
        }
    }
}

private struct CameraStage: View {
    let gun: GunSession
    let model: AppModel
    @State private var mirror = false
    @State private var delayed = false
    @State private var countdown: Int?
    @State private var request: Task<Void, Never>?
    @State private var review: GunSession.Photo?
    @Environment(\.accessibilityReduceMotion) private var reduced

    private func cancelTimer() {
        request?.cancel()
        request = nil
        countdown = nil
    }

    private func shutter() {
        if countdown != nil { cancelTimer(); return }
        if review != nil { review = nil; return }
        guard delayed else { gun.capturePhoto(); return }
        request = Task { @MainActor in
            for i in (1...3).reversed() {
                countdown = i
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
            countdown = nil
            gun.capturePhoto()
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            preview
            PhotoExposureControls(gun: gun)
                .disabled(review != nil || gun.still != nil)
            HStack(spacing: 0) {
                HStack(spacing: 14) {
                    Toggle("Mirror preview", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right", isOn: $mirror)
                        .help("Mirror the preview only").disabled(review != nil)
                    Toggle("Three-second timer", systemImage: "timer", isOn: $delayed)
                        .help("Three-second timer").disabled(review != nil || countdown != nil)
                }
                .toggleStyle(.button).labelStyle(.iconOnly).controlSize(.large)
                .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: shutter) {
                    ZStack {
                        Circle().fill(.white)
                        Circle().fill(review != nil ? Color.accentColor : Color.red).padding(4)
                        if countdown != nil { Image(systemName: "stop.fill").foregroundStyle(.white) }
                        if review != nil { Image(systemName: "camera.fill").foregroundStyle(.white) }
                    }
                    .overlay { Circle().strokeBorder(.black.opacity(0.19)) }
                    .frame(width: 54, height: 54)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain).keyboardShortcut(.space, modifiers: [])
                .disabled(!gun.shutterReady && review == nil && countdown == nil)
                .accessibilityLabel(shutterTitle).help(shutterTitle)
                Button("Show in Finder", systemImage: "folder") {
                    model.showPictures(review?.file ?? gun.lastPhoto?.file)
                }
                .disabled(gun.lastPhoto == nil)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(maxWidth: 700)
            filmstrip
        }
        .onAppear { gun.useBooth(true) }
        .onDisappear { cancelTimer(); gun.useBooth(false) }
        .onChange(of: gun.photos) { _, _ in
            review = nil
            cancelTimer()
        }
    }

    private var shutterTitle: String {
        if countdown != nil { return "Cancel countdown" }
        return review == nil ? "Take a picture" : "Return to live camera"
    }

    private var preview: some View {
        let reduced = reduced
        return ZStack {
            Color.black
            CameraImage(gun: gun, review: review, mirror: mirror)
        }
        .keyframeAnimator(initialValue: 0.0, trigger: gun.photos) { view, flash in
            view.overlay(.white.opacity(reduced ? 0 : flash))
        } keyframes: { _ in
            KeyframeTrack { MoveKeyframe(0.85); LinearKeyframe(0, duration: 0.22) }
        }
        .overlay {
            if let countdown {
                Text(String(countdown)).font(.system(size: 76, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white).frame(width: 128, height: 128).background(.black.opacity(0.42), in: .circle)
            }
        }
        .overlay(alignment: .bottom) {
            if let note = gun.photoNote {
                Text(note).font(.callout.weight(.medium)).foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(.black.opacity(0.6), in: .capsule).padding(14)
            }
        }
        .aspectRatio(4 / 3, contentMode: .fit)
        .clipShape(.rect(cornerRadius: 14))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var filmstrip: some View {
        HStack(spacing: 9) {
            if gun.recentPhotos.isEmpty {
                Text("Pictures from this session will appear here.").font(.callout).foregroundStyle(.secondary)
            } else {
                Button { review = nil } label: {
                    Label("Live", systemImage: "video.fill")
                        .frame(width: 76, height: 54)
                        .background(.quaternary, in: .rect(cornerRadius: 7))
                        .overlay { if review == nil { RoundedRectangle(cornerRadius: 7).strokeBorder(.tint, lineWidth: 2) } }
                }
                ForEach(gun.recentPhotos, id: \.file) { p in
                    Button {
                        cancelTimer()
                        review = p
                    } label: {
                        Image(decorative: p.image, scale: 1)
                            .resizable().frame(width: 72, height: 54).clipShape(.rect(cornerRadius: 7))
                            .overlay {
                                if review?.file == p.file {
                                    RoundedRectangle(cornerRadius: 7).strokeBorder(.tint, lineWidth: 2)
                                }
                            }
                    }
                    .accessibilityLabel("View \(p.file.lastPathComponent)")
                }
            }
        }
        .buttonStyle(.plain).frame(height: 54)
    }
}

import AppKit
import LightgunCore
import LightgunModel
import Observation
import os

/// Exactly one pending main-thread delivery per gun. If drawing falls
/// behind, replace the pending frame and its matching geometry together.
final class PreviewFrames: Sendable {
    typealias Frame = (image: CGImage, reading: AimReading)
    private let latest = OSAllocatedUnfairLock<Frame?>(initialState: nil)

    func offer(_ image: CGImage, reading: AimReading) -> Bool {
        latest.withLock { pending in
            let enqueue = pending == nil
            pending = (image, reading)
            return enqueue
        }
    }

    func take() -> Frame? {
        latest.withLock { pending in
            defer { pending = nil }
            return pending
        }
    }
}

/// One plugged-in gun: its connection, its camera and what's going on with both.
@MainActor @Observable final class GunSession: Identifiable {
    enum State: Equatable { case connecting, settingUp, ready, failed(String) }

    let id: USBLocation
    let plugIn: UInt64
    private(set) var cameraName: String?
    private(set) var state = State.connecting
    private(set) var info: GunConnection.Info?
    private(set) var cameraProblem: String?
    private(set) var exposureProblem: String?
    /// The camera's exposure now, in tenths of a millisecond.
    private(set) var exposure = AutoExposure.usual
    @ObservationIgnored private var auto = AutoExposure()
    @ObservationIgnored private var photoMeter = PhotoExposure()
    @ObservationIgnored private let exposureWriter = ExposureWriter()
    @ObservationIgnored private var settingExposure = false
    private(set) var usingCameraAuto = false
    private(set) var cameraRunning = false
    // Keep the shutter and filmstrip independent of live frame invalidations.
    private(set) var picture: CGImage? {
        didSet { if (oldValue == nil) != (picture == nil) { hasPicture = picture != nil } }
    }
    private var hasPicture = false
    private(set) var reading = AimReading()
    private(set) var rate = 0.0
    /// The camera is working but nothing in its picture is bright enough to be a screen.
    private(set) var seesOnlyBlack = false
    private(set) var inputs = GunInputs()
    var down: Set<GunButton> { inputs.held }
    private(set) var pictureReading = AimReading()
    /// Trying every way of finding the screen, and how the last test went.
    private(set) var test: FindingTest?
    private(set) var tested: FindingTest?
    private(set) var testResult: String?
    private(set) var learner: ButtonLearner?
    private(set) var sighting: SightCalibration?
    private(set) var sightResult: String?
    private(set) var recordingLeft: Int?
    private(set) var recordingResult: String?
    /// The last picture taken, and where it's saved.
    struct Photo { let image: CGImage, file: URL }
    private(set) var recentPhotos: [Photo] = []
    var lastPhoto: Photo? { recentPhotos.first }
    private(set) var inBooth = false
    /// How many have been taken, the one that's held up for a moment, and what to say about it.
    private(set) var photos = 0
    private(set) var still: CGImage?
    private(set) var photoNote: String?
    var settings = GunSettings() { didSet { if settings != oldValue { changed(from: oldValue) } } }

    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private var connection: GunConnection!
    @ObservationIgnored private var brain: GunBrain? { didSet { let b = brain; live.withLock { $0 = b } } }
    @ObservationIgnored private let live = OSAllocatedUnfairLock<GunBrain?>(initialState: nil)
    @ObservationIgnored private var closed = false
    @ObservationIgnored private(set) var camera: CameraSource?
    @ObservationIgnored private var worker: AimWorker!
    private var resend: Task<Void, Never>?

    /// A settings change can be queued before the port starts configuring.
    /// Button reports during that gap may be lost in the handshake.
    var readyForDemo: Bool {
        state == .ready && resend == nil && settings.on && !takesPhotos
            && sighting == nil && learner == nil && test == nil
    }

    @ObservationIgnored private var watching = 0
    @ObservationIgnored private var frames = 0
    @ObservationIgnored private var rateSince = hostTime()
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var sightingEnds: Task<Void, Never>?
    @ObservationIgnored private var stillEnds: Task<Void, Never>?
    @ObservationIgnored private var noteEnds: Task<Void, Never>?
    /// Buttons still down from before lining up began don't count.
    @ObservationIgnored private var sightingReady = false
    @ObservationIgnored private var lastFrameAt = 0.0
    @ObservationIgnored private var loggedAt = 0.0
    @ObservationIgnored private var aimedAt: UInt32?
    @ObservationIgnored private var readyAt: Double?

    init(id: USBLocation, plugIn: UInt64 = 0, port: String, camera: CameraSource?, wait: Double, model: AppModel) {
        self.id = id; self.plugIn = plugIn; self.camera = camera; cameraName = camera?.name; self.model = model
        // Aim and buttons go straight to the brain on their own queues. Only what's drawn waits for the main thread.
        let live = live
        connection = GunConnection(path: port) { [weak self] e in
            if case .buttons(let b, _, _) = e { live.withLock { $0 }?.handle(buttons: b) }
            DispatchQueue.main.async { self?.handle(e) }
        }
        let preview = PreviewFrames()
        worker = AimWorker(board: board, onOutput: { [weak self] o in
            let aim = live.withLock { $0 }?.handle(o.reading)
            DispatchQueue.main.async { self?.show(o, aim) }
        },
        onPicture: { [weak self] p in
            guard let image = p.image, preview.offer(image, reading: p.reading) else { return }
            DispatchQueue.main.async {
                if let frame = preview.take() { self?.show(frame.image, reading: frame.reading) }
            }
        })
        connection.open(after: wait)
    }

    var crosshair: Crosshair {
        get { settings.crosshairOverride ?? model.settings.crosshair }
        set { settings.crosshairOverride = newValue }
    }
    var showShots: Bool {
        get { settings.showShotsOverride ?? model.settings.showShots }
        set { settings.showShotsOverride = newValue }
    }
    var displayName: String { settings.name.isEmpty ? "Lightgun" : settings.name }
    var modelActive: Bool {
        guard info != nil, settings.on, !hasFailed else { return false }
        // Re-sending a mapping briefly puts a connected gun into setup.
        // Keep its colour and turntable angle through that handshake.
        return state == .ready || readyAt != nil
    }
    var key: String { info?.id ?? id.description }
    var colour: NSColor { Self.colour(settings.colour) }
    static func colour(_ i: Int) -> NSColor { colours[abs(i % colours.count)] }
    static let colours: [NSColor] = [.systemBlue, .systemRed, .systemGreen, .systemOrange, .systemPurple, .systemYellow]
    var board: CameraBoard {
        var b = CameraBoard(name: cameraName ?? "")
        if let l = settings.lens { b.lens = l }
        if let u = settings.upsideDown { b.upsideDown = u }
        return b
    }
    /// Matching needs the screen. Controller mode only needs it for reload.
    var needsScreen: Bool { aims || cameraRunning && !takesPhotos && watching > 0 }
    var aims: Bool { cameraRunning && !takesPhotos && (settings.mode.aims || settings.controller.reload != nil || test != nil || recordingLeft != nil || sighting != nil) }
    /// The app clicks for it, and keeps the pointer out of sight meanwhile.
    var clicksFromApp: Bool { settings.on && !inBooth && settings.mode.clicksFromApp && !hasFailed }
    /// Its camera is for taking pictures.
    var takesPhotos: Bool { settings.on && (inBooth || settings.mode.takesPhotos) }
    var status: String {
        switch state {
        case .connecting: "Connecting…"
        case .settingUp: "Setting up…"
        case .failed(let why): why
        case .ready:
            if !settings.on { "Off" }
            else if camera == nil { "Ready, but its camera wasn’t found" }
            else if let p = cameraProblem ?? exposureProblem { p }
            else if !cameraRunning { settings.mode == .controller ? "Ready" : "Waiting for camera permission" }
            else if takesPhotos { "Ready to take pictures" }
            else if settings.mode == .controller { "Ready" }
            else if !model.screenRunning { "Waiting for screen permission" }
            else if settings.mode.clicksFromApp, !model.simulated, !model.granted.contains(.shortcuts) { "Waiting for clicking permission" }
            else if !reading.trusted { model.aimScreens.count > 1 ? "Can’t see a screen" : "Can’t see the screen" }
            else { model.aimScreens.count > 1 ? model.screenName(reading.screen).map { "Aiming at \($0)" } ?? "Aiming" : "Aiming" }
        }
    }

    // MARK: Gun

    private func handle(_ e: GunConnection.Event) {
        switch e {
        case .identified(let i):
            info = i; state = .settingUp
            settings = model.settings(for: i.id); loaded = true
            settings.kickOn = false   // every time a gun connects, until the person turns it on
            appLog.notice("Gun \(i.id.suffix(4), privacy: .public) at \(self.id.description, privacy: .public) is \(self.settings.name, privacy: .public), firmware \(i.firmware, privacy: .public), kick off")
            let simulate = model.simulated
            let brain = GunBrain(id: key, settings: settings, owner: model.owner, connection: connection, pointer: model.pointer,
                                 photo: { [weak self] time in DispatchQueue.main.async { self?.takePhoto(at: time) } },
                                 shot: { [weak self] x, y, screen in DispatchQueue.main.async { self?.shotLanded(x, y, on: screen) } }) { k, down in if !simulate { ShortcutPresser.press(k, down: down) } }
            self.brain = brain
            setUpWorker(); send(); startCamera()
        case .ready:
            state = .ready; readyAt = hostTime()
            if sighting != nil { sightingReady = down.isEmpty; updateTarget() }
        case .buttons(let b, let first, let second):
            if !b.isEmpty { model.noteUse(id) }
            let pressed = b.subtracting(down)
            if b != down { inputs.report(b) }
            if sighting != nil { sight(pressed, all: b) }
            if learner != nil {
                learner?.update(first: first, second: second)
                if let r = learner?.result { learner = nil; settings.slots = r; send() }
            }
        case .failed(let why, let canRetry):
            state = .failed(why); inputs.report([]); lineUpSights(false); brain?.stop(); stopCamera(); model.refreshFeed(); model.overlay.removeCrosshair(key)
            if canRetry { model.reconnect(self, afterRunning: readyAt.map { hostTime() - $0 } ?? 0) }
        }
    }

    private func changed(from old: GunSettings) {
        guard loaded else { return }
        model.save(settings, for: key)
        if old.photoExposure != settings.photoExposure {
            if takesPhotos { resetExposure(start: exposure, adjusting: settings.photoExposure != nil) }
            var other = old
            other.photoExposure = settings.photoExposure
            if settings == other { return }     // Never reconfigure the gun or restart the feed for a slider.
        }
        if !takesPhotos, old.exposure != settings.exposure || old.autoExposure != settings.autoExposure { resetExposure() }
        if old.lens != settings.lens || old.upsideDown != settings.upsideDown || old.boreSignX != settings.boreSignX || old.boreSignY != settings.boreSignY
            || old.sightX != settings.sightX || old.sightY != settings.sightY { setUpWorker() }
        if old.mode != settings.mode || old.crosshairOverride != settings.crosshairOverride {
            model.overlay.removeCrosshair(key)
        }
        if old.showShotsOverride != settings.showShotsOverride && !showShots { model.overlay.removeShot(key) }
        if old.mode.takesPhotos != settings.mode.takesPhotos { changeCameraUse() }
        if old.on != settings.on { turned(on: settings.on) }
        model.refreshFeed()
        guard old.forGun != settings.forGun else { brain?.update(effectiveSettings); return }
        // Turning the gun, its mode or its kick off never waits. Other changes gather for a moment, as sending them takes a second.
        send(after: old.on != settings.on || old.mode != settings.mode || old.kickOn && !settings.kickOn ? 0 : 0.4)
    }

    /// Off is instant for the pointer and the shortcuts. The gun's own buttons take up to a second to hear about it.
    private func turned(on: Bool) {
        appLog.notice("\(self.settings.name, privacy: .public) turned \(on ? "on" : "off", privacy: .public)")
        if on { startCamera(); return }
        lineUpSights(false); learner = nil
        brain?.stop()
        endTest()
        stopCamera(); cameraProblem = nil; still = nil; reading = AimReading(); seesOnlyBlack = false
        model.stopMarks(for: self); model.overlay.removeCrosshair(key)
    }

    private func send(after delay: Double = 0) {
        if model.simulated { model.stopDemo() }
        resend?.cancel()
        resend = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled, let self else { return }
            self.resend = nil
            guard let info = self.info, let brain = self.brain, !self.hasFailed else { return }
            self.state = .settingUp; self.updateTarget()
            // From firmware 1.9 the centre goes to joystick axes and leaves the pointer alone. Older guns hold their last position.
            let effective = self.effectiveSettings
            let holdCentre = (effective.mode.usesJoystick || !self.settings.on) && (info.major, info.minor) >= (1, 9)
            brain.apply(effective, holdCentre: holdCentre, silent: self.learner != nil || self.sighting != nil)
        }
    }
    private var hasFailed: Bool { if case .failed = state { true } else { false } }

    func learnButtons(_ on: Bool) { lineUpSights(false); learner = on ? ButtonLearner() : nil; send() }

    // MARK: Sights

    /// The offset stored in the gun itself.
    private var gunBore: CGPoint { info.map { CGPoint(x: $0.boreX / 100 * settings.boreSignX, y: $0.boreY / 100 * settings.boreSignY) } ?? .zero }
    /// Where the aim is taken from in the camera's picture, from its middle, in fractions of its size.
    var bore: CGPoint { CGPoint(x: gunBore.x + settings.sightX, y: gunBore.y + settings.sightY) }
    private func setUpWorker() { if info != nil { worker.configure(board: board, boreX: bore.x, boreY: bore.y) } }

    var canLineUp: Bool { cameraRunning && !takesPhotos && state == .ready && (model.screenRunning || model.granted.contains(.screen)) && recordingLeft == nil && test == nil }
    /// Shows a target on every screen and waits for a few shots at it. The buttons do nothing else meanwhile.
    func lineUpSights(_ on: Bool) {
        guard on != (sighting != nil) else { return }
        sightingEnds?.cancel(); sightingEnds = nil
        if on {
            model.guns.forEach { $0.lineUpSights(false) }     // one target, one gun
            if learner != nil { learner = nil }
            sightResult = nil; sightingReady = false; sighting = SightCalibration(); model.overlay.removeCrosshair(key); updateTarget()
            sightingEnds = Task { [weak self] in
                try? await Task.sleep(for: .seconds(90)); guard !Task.isCancelled else { return }
                self?.sightResult = "Nothing was changed. That took too long, so it stopped."; self?.lineUpSights(false)
            }
        } else { sighting = nil; model.overlay.showTarget(nil) }
        send(); model.refreshFeed()
    }
    private func updateTarget() {
        guard let s = sighting else { return }
        model.overlay.showTarget(state != .ready ? "Getting ready…" : s.missed ? "The gun can’t see the screen. Step back a little and try again."
            : "Look down the sights at the red dot and pull the trigger. Shot \(min(s.count + 1, SightCalibration.shots)) of \(SightCalibration.shots). Any other button cancels.")
    }
    private func sight(_ pressed: Set<GunButton>, all: Set<GunButton>) {
        guard state == .ready, sightingReady else { if all.isEmpty, state == .ready { sightingReady = true }; return }
        guard !pressed.isEmpty else { return }
        guard pressed == [.trigger] else { sightResult = "Cancelled. Nothing was changed."; return lineUpSights(false) }
        sighting?.shoot(at: hostTime())
        guard let r = sighting?.result else { return updateTarget() }
        let x = r.x - gunBore.x, y = r.y - gunBore.y
        if abs(x) <= GunSettings.sightRange, abs(y) <= GunSettings.sightRange { settings.sightX = x; settings.sightY = y; sightResult = "Lined up. Use the sliders for small changes." }
        else { sightResult = "Those shots were too far from the target, so nothing was changed. Try again." }
        lineUpSights(false)
    }

    // MARK: Camera

    /// For a camera that macOS found after the gun.
    func attach(_ c: CameraSource) {
        guard camera == nil else { return }
        appLog.notice("Camera \(c.name, privacy: .public) turned up after its gun")
        camera = c; cameraName = c.name
        setUpWorker()
        startCamera()
    }
    /// Says what went wrong and tries again shortly, for as long as the gun is plugged in.
    private func cameraStopped(_ why: String) {
        guard cameraRunning, !closed else { return }
        appLog.error("Camera problem: \(why, privacy: .public)")
        cameraProblem = why; stopCamera(); model.overlay.removeCrosshair(key); model.refreshFeed()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.startCamera() }
    }

    private func stopCamera() {
        exposureWriter.cancel()
        cameraRunning = false
        camera?.stop()
        picture = nil
        resetRate()
    }

    func startCamera() {
        guard let camera, !closed, !cameraRunning, settings.on, info != nil, !hasFailed, model.simulated || Permission.camera.isGranted else { return }
        cameraRunning = true; lastFrameAt = hostTime() + 3
        resetRate()
        resetExposure()
        camera.start(into: worker) { [weak self] why in DispatchQueue.main.async { self?.cameraStopped(why) } }
        if !model.simulated { model.feed.add(worker, id: id.description) }
        model.refreshFeed()
    }

    /// Separate metering and preferences for room photos and screen tracking.
    func resetExposure(start: Int = AutoExposure.usual, adjusting: Bool = false) {
        if takesPhotos {
            photoMeter = PhotoExposure(start: start)
            setExposure(settings.photoExposure.map(PhotoExposure.bounded) ?? photoMeter.exposure, adjusting: adjusting)
        } else {
            auto = AutoExposure()
            setExposure(settings.autoExposure ? auto.exposure : settings.exposure)
        }
    }

    private func setExposure(_ shutter: Int, adjusting: Bool = false) {
        guard !closed, cameraRunning, let camera else { return }
        exposure = shutter
        settingExposure = true
        exposureProblem = nil
        usingCameraAuto = false
        worker.use(exposure: shutter)
        exposureWriter.set(shutter, on: camera, photos: takesPhotos, adjusting: adjusting) { [weak self] result in
            guard let self else { return }
            self.settingExposure = false
            switch result {
            case .applied: break
            case .cameraAuto: self.usingCameraAuto = true
            case .failed(let problem): self.exposureProblem = problem
            }
        }
    }

    @ObservationIgnored private var previewSince = 0.0
    @ObservationIgnored private var photoRateSince: Double?
    private func resetRate() {
        previewSince = hostTime()
        frames = 0
        rate = 0
        rateSince = previewSince
        photoRateSince = nil
    }

    /// Count intervals between capture timestamps, independent of how often
    /// the window is drawn or how long the main thread happens to be busy.
    private func measurePhotoRate(at time: Double) {
        guard let start = photoRateSince, time > start else {
            photoRateSince = time
            frames = 0
            return
        }
        frames += 1
        if time - start >= 0.75 {
            rate = Double(frames) / (time - start)
            frames = 0
            photoRateSince = time
        }
    }

    private func show(_ o: AimWorker.Output, _ aim: (x: Double, y: Double)?) {
        guard cameraRunning else { return }
        let r = o.reading
        lastFrameAt = r.time
        if cameraProblem != nil { cameraProblem = nil }
        guard (o.job == .photos) == takesPhotos else { return }
        if takesPhotos {
            measurePhotoRate(at: r.time)
            if settings.photoExposure == nil, !settingExposure, !usingCameraAuto, exposureProblem == nil,
               let sample = o.photoLight, let next = photoMeter.update(sample, time: r.time) {
                setExposure(next)
            }
            return
        }
        frames += 1
        sighting?.see(r)
        if r.trusted, r.screen != aimedAt { aimedAt = r.screen; appLog.notice("\(self.settings.name, privacy: .public) aims at \(self.model.screenName(r.screen) ?? "a screen", privacy: .public)") }
        if o.moved { model.noteUse(id) }
        if let l = o.light {
            if seesOnlyBlack != (l.brightest < AimWorker.black) { seesOnlyBlack = l.brightest < AimWorker.black }
            if settings.autoExposure, test == nil, let next = auto.update(l, time: r.time) {
                appLog.notice("Exposure \(Self.ms(self.exposure), privacy: .public) to \(Self.ms(next), privacy: .public), high \(l.high), clipped \(l.clipped, format: .fixed(precision: 2))"); setExposure(next)
            }
            let now = hostTime()
            if now - loggedAt > 10 { loggedAt = now; logState(r, l) }
        }
        if let step = test?.update(r) { take(step) }
        model.updateMarks(for: self, r)
        if settings.mode.aims, sighting == nil { model.overlay.crosshair(key, at: aim, on: display(r.screen), design: crosshair, colour: colour, size: settings.crosshairScale) }
        let now = hostTime()
        if now - rateSince >= 0.5 { rate = Double(frames) / (now - rateSince); frames = 0; rateSince = now; reading = r }
        else if r.trusted != reading.trusted || r.trusted && r.screen != reading.screen { reading = r }
    }
    /// Shows where a shot landed, for a moment, if that's wanted. Otherwise nothing is left of it.
    private func shotLanded(_ x: Double, _ y: Double, on screen: UInt32) { if showShots, !takesPhotos, sighting == nil { model.overlay.shot(key, at: (x, y), on: display(screen), colour: colour) } }
    /// The pretend camera sees a made-up screen. That counts as the real one.
    private func display(_ screen: UInt32) -> CGDirectDisplayID { model.simulated ? model.screen?.displayID ?? 0 : screen }
    /// Only numbers, never what's on a screen.
    private func logState(_ r: AimReading, _ l: Light) {
        let c = r.corners, size = c.count == 4 ? hypot(c[1].x - c[0].x, c[1].y - c[0].y) / 640 : 0
        appLog.notice("Camera \(self.rate, format: .fixed(precision: 1)) a second at \(Self.ms(self.exposure), privacy: .public), brightest \(l.brightest), high \(l.high), clipped \(l.clipped, format: .fixed(precision: 2)). Looking for \(self.model.marks.rawValue, privacy: .public), \(self.model.screenRunning ? "watching" : "not watching", privacy: .public) the screens. Trusted \(r.trusted), score \(r.score, format: .fixed(precision: 2)), without marks \(r.plainScore, format: .fixed(precision: 2)), marks \(r.marks), at \(r.x, format: .fixed(precision: 2)) \(r.y, format: .fixed(precision: 2)), screen \(size, format: .fixed(precision: 2)) of the picture, \(r.cost, format: .fixed(precision: 1)) ms")
    }
    /// Starts the camera again if it has gone quiet.
    func checkCamera() { if cameraRunning, hostTime() - lastFrameAt > 3 { cameraStopped("The camera stopped sending pictures. Trying again…") } }

    func watch(_ on: Bool) {
        let before = watching
        watching = max(0, watching + (on ? 1 : -1))
        guard !closed, (before == 0) != (watching == 0) else { return }
        worker.wantPictures(watching > 0)
        if watching == 0, !takesPhotos { picture = nil }
        model.refreshFeed()
    }
    static func ms(_ v: Int) -> String { String(format: "%.1f ms", Double(v) / 10) }

    /// What to look for in the camera's pictures.
    func look(for marks: ScreenMarks, scale: Double, visible: Bool) {
        worker.use(marks: marks, scale: scale, visible: visible)
    }

    /// What the camera's pictures are for just now.
    func refreshJob() { worker.use(for: takesPhotos ? .photos : needsScreen ? .aiming : .nothing) }

    // MARK: Pictures

    /// Photo mode is a temporary routing change. It never writes a new
    /// mode to the profile, even on unplug, app quit or camera failure.
    private var effectiveSettings: GunSettings {
        guard inBooth else { return settings }
        var temporary = settings
        temporary.mode = .photos
        return temporary
    }

    var canEnterBooth: Bool {
        modelActive && cameraRunning && learner == nil && test == nil && sighting == nil && recordingLeft == nil
    }

    func useBooth(_ on: Bool) {
        guard !closed, on != inBooth, !on || canEnterBooth else { return }
        let wasTakingPhotos = takesPhotos
        inBooth = on
        if wasTakingPhotos != takesPhotos {
            model.overlay.removeCrosshair(key)
            model.stopMarks(for: self)
            changeCameraUse()
            send()
        }
        model.refreshFeed()
    }

    var shutterReady: Bool {
        inBooth && state == .ready && resend == nil && takesPhotos && cameraRunning && hasPicture
    }
    func capturePhoto() {
        guard shutterReady else { return }
        takePhoto(at: hostTime())
    }

    /// From looking for a screen to taking pictures, or back.
    private func changeCameraUse() {
        if takesPhotos { lineUpSights(false); endTest(); reading = AimReading(); seesOnlyBlack = false }
        resetRate()
        picture = nil; still = nil; photoNote = nil; resetExposure()
    }
    /// One that was on its way when the camera stopped, or when nobody needs it any more, doesn't count.
    private func show(_ i: CGImage?, reading: AimReading) {
        guard cameraRunning, reading.time >= previewSince, takesPhotos || watching > 0 else { return }
        // Only publish geometry at preview cadence, paired with the exact
        // frame. The aiming worker still handles every camera reading.
        if !takesPhotos { pictureReading = reading }
        picture = i
    }

    /// The trigger was pulled at `time`.
    private func takePhoto(at time: Double) {
        guard takesPhotos else { return }
        let album = model.album, gun = settings.name, camera = cameraName ?? ""
        worker.takePhoto(at: time) { [weak self] p in
            guard let image = p?.image else { DispatchQueue.main.async { self?.say("The camera isn’t ready yet", for: 3) }; return }
            DispatchQueue.main.async { self?.hold(image) }
            let saved = Result { try album.save(image, gun: gun, camera: camera) }
            DispatchQueue.main.async { self?.saved(image, saved) }
        }
    }
    /// The shutter: a click, a flash, and the picture held still for a moment.
    private func hold(_ image: CGImage) {
        photos += 1; still = image; photoNote = nil; model.shutter()
        stillEnds?.cancel(); stillEnds = Task { [weak self] in try? await Task.sleep(for: .seconds(0.7)); if !Task.isCancelled { self?.still = nil } }
    }
    private func saved(_ image: CGImage, _ r: Result<URL, Error>) {
        switch r {
        case .success(let file):
            recentPhotos.insert(Photo(image: image, file: file), at: 0)
            if recentPhotos.count > 6 { recentPhotos.removeLast() }
            say("Saved", for: 1.5)
        case .failure(let e): appLog.error("Picture not saved: \(e.localizedDescription, privacy: .public)"); say("Couldn’t save it. \(e.localizedDescription)", for: 5)
        }
    }
    private func say(_ note: String, for seconds: Double) {
        photoNote = note
        noteEnds?.cancel(); noteEnds = Task { [weak self] in try? await Task.sleep(for: .seconds(seconds)); if !Task.isCancelled { self?.photoNote = nil } }
    }

    // MARK: Finding the best way

    func startTest() {
        guard cameraRunning, !takesPhotos, test == nil else { return }
        model.previewMarks(false)
        model.guns.forEach { $0.endTest() }       // they share the marks, so one at a time
        testResult = nil; tested = nil; test = FindingTest(); model.refreshFeed()
    }
    func endTest() {
        guard test != nil else { return }
        test = nil; model.trial = nil; resetExposure(); model.refreshFeed()
    }
    private func take(_ step: FindingTest.Step) {
        guard let t = test else { return }
        if let (way, r) = t.last {
            appLog.notice("Test: \(way.marks.rawValue, privacy: .public) at \(Self.ms(way.exposure), privacy: .public) found it in \(Int(r.found * 100))%, score \(r.score, format: .fixed(precision: 2)), \(r.cost, format: .fixed(precision: 1)) ms")
        }
        switch step {
        case .use(let way): model.trial = way.marks; if way.exposure != t.last?.way.exposure { setExposure(way.exposure) }
        case .forget: worker.forget()
        case .done:
            tested = t; endTest()
            guard let best = t.best else { testResult = "None of them found the screen. Aim at the middle of it and try again."; return }
            use(best); testResult = "\(best.marks == .none ? "Nothing drawn" : best.marks.title) at \(Self.ms(best.exposure)) worked best, so that’s what it uses now."
        }
    }
    func use(_ way: FindingTest.Way) { model.settings.marks = way.marks; settings.autoExposure = false; settings.exposure = way.exposure }

    func record() {
        guard cameraRunning, !takesPhotos, recordingLeft == nil, info != nil else { return }
        recordingResult = nil; recordingLeft = 30; model.refreshFeed()
        Task {
            let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted))
            let file = model.folder.appendingPathComponent("Recordings/\(PhotoAlbum.fileName(settings.name)) \(stamp).lgrec")
            do {
                let r = try Recorder(file: file, info: RecordingInfo(lens: board.lens, upsideDown: board.upsideDown, boreX: bore.x, boreY: bore.y, camera: cameraName ?? "", exposure: exposure))
                worker.record(to: r)
                for left in stride(from: 29, through: 0, by: -1) where settings.on && !takesPhotos { try await Task.sleep(for: .seconds(1)); recordingLeft = left }
                worker.record(to: nil)
                let skipped = try await r.finish()
                recordingResult = "Saved." + (skipped > 0 ? " \(skipped) pictures were skipped because the Mac was busy." : "")
                NSWorkspace.shared.activateFileViewerSelecting([file])
            } catch { worker.record(to: nil); recordingResult = "The recording couldn’t be saved. \(error.localizedDescription)" }
            recordingLeft = nil; model.refreshFeed()
        }
    }

    /// Kick off, then let go. Runs `done` even if the gun is frozen.
    func close(done: (@Sendable () -> Void)? = nil) {
        closed = true; inBooth = false; inputs.report([]); lineUpSights(false); resend?.cancel(); brain?.stop(); stopCamera(); model.feed.remove(id: id.description); model.overlay.removeCrosshair(key)
        connection.close(done: done)
    }
}

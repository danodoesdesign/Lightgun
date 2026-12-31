import AppKit
import AudioToolbox
import LightgunCore
import Observation
import Simulation
import os

/// Read it with: log show --last 5m --predicate 'subsystem == "design.dano.lightgun"'
let appLog = LightgunIdentity.app(simulated: LightgunIdentity.isPreview).logger(category: "app")

@MainActor @Observable final class AppModel {
    let menu: MenuPreferences
    private(set) var guns: [GunSession] = [] {
        didSet { menu.presence.isConnected = !guns.isEmpty }
    }
    private(set) var screens: [NSScreen] = NSScreen.screens
    private(set) var screenRunning = false
    private(set) var screenProblem: String?
    private(set) var granted: Set<Permission> = []
    /// Allowed in System Settings, but macOS won't tell this running copy until it's reopened.
    private(set) var needsRelaunch: Set<Permission> = []
    @ObservationIgnored private var asking = false
    var settings: AppSettings { didSet { if settings != oldValue { settingsChanged(from: oldValue) } } }

    /// Preview has simulated guns and its own settings.
    let simulated: Bool
    let folder: URL
    let owner = PointerOwner()
    /// Preview has its own pointer and never moves the Mac’s.
    let pointer: ScreenPointer
    let pretendPointer: PretendMacPointer?
    @ObservationIgnored let overlay = Overlays()
    @ObservationIgnored let viewfinders = Viewfinders()
    /// Where the guns' pictures go.
    let album: PhotoAlbum
    @ObservationIgnored private(set) var feed: ScreenFeed!
    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private var watcher: USBWatcher?
    @ObservationIgnored private var firstSeen: [UInt64: Double] = [:]
    @ObservationIgnored private var tries: [UInt64: Int] = [:]
    @ObservationIgnored private var cameraCheck: Timer?
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var feedTask: Task<Void, Never>?
    @ObservationIgnored private var feedDisplays: [CGDirectDisplayID] = []
    @ObservationIgnored private var offKey: GlobalKey?
    @ObservationIgnored private var markRules: [USBLocation: MarkRule] = [:]
    @ObservationIgnored private var markPlaces: [USBLocation: MarkRule.Place] = [:]
    /// The marks being tried in a test, instead of the chosen ones.
    @ObservationIgnored var trial: ScreenMarks? { didSet { if trial != oldValue { refreshMarks() } } }
    @ObservationIgnored private var inUse: Set<USBLocation> = []
    @ObservationIgnored private var pretend: [PretendGun] = []
    private(set) var demoRunning = false
    @ObservationIgnored private var demoTask: Task<Void, Never>?

    init(simulated: Bool) {
        self.simulated = simulated
        menu = MenuPreferences(simulated: simulated)
        folder = menu.identity.supportDirectoryURL
        album = PhotoAlbum(folder: simulated ? folder.appendingPathComponent("Pictures") : URL.picturesDirectory.appendingPathComponent("Lightgun"))
        let pretend = simulated ? PretendMacPointer() : nil; pretendPointer = pretend; pointer = pretend.map { ScreenPointer($0) } ?? ScreenPointer()
        store = SettingsStore(folder: folder); settings = simulated ? AppSettings() : store.load()
        feed = ScreenFeed { [weak self] why in DispatchQueue.main.async { self?.feedStopped(why) } }
        if simulated {
            // A UI preview must never cover a real game or need macOS access.
            overlay.hidesTarget = true
            overlay.hidesCrosshairs = true
            viewfinders.isHidden = true
        }
        checkPermissions(); overlay.use(aimScreens); usePointer()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkPermissions(); Task { await self?.askAfresh() } }
        }
        // Nobody is playing then, and whoever comes back wants to see the pointer.
        for n in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] { NSWorkspace.shared.notificationCenter.addObserver(forName: n, object: nil, queue: nil) { [pointer] _ in pointer.reveal() } }
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: nil) { [pointer] _ in pointer.reveal() }
        if simulated { addPretendGuns() } else {
            watcher = USBWatcher { [weak self] in MainActor.assumeIsolated { self?.scan() } }
            offKey = GlobalKey { [weak self] in self?.turnGuns(on: self?.guns.contains { $0.settings.on } == false) }
            scan()
            cameraCheck = .scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.guns.forEach { $0.checkCamera() } } }
        }
    }

    // MARK: Guns

    private func addPretendGuns() {
        // Connection order is deliberately nondeterministic. Assign each
        // simulated colour and name by ID before the two handshakes race.
        for (i, key) in ["1111", "2222"].enumerated() {
            var device = GunSettings()
            device.name = "Gun \(i + 1)"
            device.colour = 1 - i
            device.mode = .pointerOnClick
            device.pointerOnClick[.trigger].action = .click(i == 0 ? .left : .right)
            settings.guns[key] = device
        }
        pretend = [PretendGun(id: [1, 1, 1, 1]), PretendGun(id: [2, 2, 2, 2])]
        guns = pretend.enumerated().map { i, g in GunSession(id: USBLocation(UInt32(0x01110000 * (i + 1))), port: g.path, camera: i == 0 ? nil : SimulatedCamera(), wait: 0.1, model: self) }
        screenRunning = true
        // The first one's camera turns up late, as a real one can.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.guns.first?.attach(SimulatedCamera()) }
    }

    /// Presses and lets go of a pretend gun's button, by its bit.
    func pressPretend(_ i: Int, _ bit: UInt8) async { pretend[i].press(bit); try? await Task.sleep(for: .milliseconds(80)); pretend[i].press(0) }

    func holdPretend(_ i: Int, _ first: UInt8, _ second: UInt8 = 0) {
        guard simulated, pretend.indices.contains(i) else { return }
        pretend[i].press(first, second)
    }

    func pretendState(_ i: Int) -> PretendGun.State { pretend[i].state }

    var canPlayDemo: Bool {
        simulated && pretend.count == 2 && guns.count == 2 && guns.allSatisfy(\.readyForDemo)
    }

    // Start the guided preview on first opening the menu. A slow handshake
    // must not spend the demo while the menu is still closed or unavailable.
    @ObservationIgnored private var playedOnOpen = false

    func playDemoOnOpen() async {
        guard canPlayDemo, !playedOnOpen, !demoRunning else { return }
        do { try await Task.sleep(for: .milliseconds(850)) } catch { return }
        guard canPlayDemo, !playedOnOpen, !demoRunning else { return }
        toggleDemo()
    }

    /// A short, repeatable exercise in Lightgun Preview. Inputs travel over
    /// the two simulated serial ports and use the usual live input path.
    func toggleDemo() {
        if demoRunning { stopDemo(); return }
        guard canPlayDemo else { return }
        playedOnOpen = true
        demoRunning = true
        demoTask = Task { [weak self] in
            let sequence: [(UInt8, UInt8, UInt8, UInt8, Int)] = [
                (1, 0, 2, 0, 690), (0, 0, 0, 0, 370),
                (2, 0, 1, 0, 760), (0, 0, 0, 0, 290),
                (2, 0, 0, 1, 460), (0, 0, 0, 2, 430),
                (8, 0, 0, 4, 430), (32, 0, 0, 8, 430),
                (0, 0, 0, 0, 320), (35, 0, 4, 1, 1150),
                (0, 0, 0, 0, 540), (4, 0, 8, 0, 640),
                (16, 0, 32, 0, 640), (0, 0, 0, 0, 350),
                (0, 1, 16, 0, 380), (0, 8, 4, 0, 380),
                (0, 2, 0, 0, 380), (0, 4, 2, 0, 380),
                (0, 0, 0, 0, 650), (1, 0, 1, 0, 390),
            ]
            for (first, pad, other, otherPad, ms) in sequence {
                guard let self, !Task.isCancelled else { return }
                guard self.canPlayDemo else {
                    self.stopDemo()
                    return
                }
                self.holdPretend(0, first, pad)
                self.holdPretend(1, other, otherPad)
                do { try await Task.sleep(for: .milliseconds(ms)) } catch { return }
            }
            self?.stopDemo()
        }
    }

    func stopDemo() {
        guard simulated, demoRunning else { return }
        demoTask?.cancel()
        demoTask = nil
        demoRunning = false
        for gun in pretend { gun.press(0) }
    }

    /// Refresh discovery without interrupting working guns. Preview
    /// must never fall through to the real USB or permission checks.
    func refreshDevices() {
        if !simulated {
            checkPermissions()
            scan()
        }
        for gun in guns {
            gun.checkCamera()
            gun.startCamera()
        }
    }

    private func scan() {
        let found = GunFinder.guns(in: GunFinder.scan()), now = hostTime()
        let gone = GunFinder.gone(open: Dictionary(uniqueKeysWithValues: guns.map { ($0.id, $0.plugIn) }), now: found)
        for g in guns where gone.contains(g.id) { appLog.notice("Gun at \(g.id.description, privacy: .public) was unplugged or swapped"); drop(g) }
        firstSeen = firstSeen.filter { seen in found.contains { $0.gun.plugIn == seen.key } }
        for f in found { if let c = f.camera, let g = guns.first(where: { $0.id == f.gun.location }), g.camera == nil { g.attach(GunCamera(c)) } }
        for f in found where !guns.contains(where: { $0.id == f.gun.location }) {
            let seen = firstSeen[f.gun.plugIn] ?? now; firstSeen[f.gun.plugIn] = seen
            // The camera can turn up a little after the gun.
            guard f.camera != nil || now - seen > 3 else { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.scan() }; continue }
            appLog.notice("Gun at \(f.gun.location.description, privacy: .public), camera \(f.camera?.name ?? "not found", privacy: .public)")
            guns.append(GunSession(id: f.gun.location, plugIn: f.gun.plugIn, port: f.port, camera: f.camera.map { GunCamera($0) }, wait: max(0, 2 - (now - seen)), model: self))
        }
        guns.sort { $0.id.raw < $1.id.raw }
        refreshActivity(); refreshFeed(); refreshMarks()
    }

    func disconnectPretend(_ g: GunSession) {
        guard simulated else { return }
        drop(g)
        refreshFeed()
    }

    private func drop(_ g: GunSession) {
        g.close(); guns.removeAll { $0 === g }; markRules[g.id] = nil; markPlaces[g.id] = nil
    }

    /// The connection broke but the gun may still be plugged in. Tries again a few times, a little later each time.
    func reconnect(_ g: GunSession, afterRunning: Double) {
        if afterRunning > 30 { tries[g.plugIn] = 0 }
        let n = tries[g.plugIn, default: 0]; guard !simulated, n < 5 else { return }
        tries[g.plugIn] = n + 1
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(2 + 2 * n)) { [weak self, weak g] in
            guard let self, let g, guns.contains(where: { $0 === g }) else { return }
            appLog.notice("Trying the gun at \(g.id.description, privacy: .public) again"); drop(g); scan()
        }
    }

    func settings(for id: String) -> GunSettings {
        if let s = settings.guns[id] { return s }
        var s = GunSettings(); let n = settings.guns.count; s.name = "Gun \(n + 1)"; s.colour = n % GunSession.colours.count
        settings.guns[id] = s; return s
    }
    func save(_ s: GunSettings, for id: String) { settings.guns[id] = s }
    /// The toolbar, inspector and camera share the same settings sheet.
    var globalPage: GlobalPage?
    var needsPermission: Bool {
        !simulated && (!granted.isSuperset(of: [.camera, .screen])
            || (guns.contains { $0.settings.on && $0.settings.mode.clicksFromApp } && !granted.contains(.shortcuts)))
    }
    private(set) var previewingMarks = false
    @ObservationIgnored private var previewEnd: Task<Void, Never>?

    /// Let the user inspect the physical size on the selected displays.
    /// This temporary preview never changes the automatic timing rule.
    func previewMarks(_ show: Bool) {
        previewEnd?.cancel()
        previewEnd = nil
        let next = show && marks != .none && trial == nil
        if previewingMarks != next { previewingMarks = next; refreshMarks() }
        guard next else { return }
        previewEnd = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            self?.previewMarks(false)
        }
    }

    func useSmallMarks() {
        var next = settings
        next.showMarks = .whenNeeded
        next.marks = .edges
        next.markScale = 0.7
        settings = next
    }

    private func settingsChanged(from old: AppSettings) {
        if old.display != settings.display || old.anyScreen != settings.anyScreen { screensChanged() }
        if old.marks != settings.marks || old.showMarks != settings.showMarks {
            if settings.marks == .none { previewMarks(false) }
            markPlaces = [:]
            markRules = [:]
            refreshMarks()
        } else if old.markScale != settings.markScale {
            refreshMarks()
        }
        if old.crosshair != settings.crosshair, settings.crosshair == .none { guns.forEach { overlay.removeCrosshair($0.key) } }
        guard !simulated else { return }
        saving?.cancel(); let store = store, s = settings
        saving = Task { try? await Task.sleep(for: .milliseconds(300)); if !Task.isCancelled { try? store.save(s) } }
    }

    /// Without this macOS starves the app as soon as a game is running.
    private func refreshActivity() {
        if !guns.isEmpty, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Following a lightgun")
        } else if guns.isEmpty, let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
    }

    /// Switches every gun's kick off and lets go of them. Always finishes, even with a frozen gun.
    func shutDown() async {
        stopDemo()
        if !simulated { saving?.cancel(); try? store.save(settings) }
        let guns = guns; self.guns = []
        await withTaskGroup(of: Void.self) { group in
            group.addTask { try? await Task.sleep(for: .seconds(3)) }
            group.addTask { @MainActor in
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    let all = DispatchGroup(); for g in guns { all.enter(); g.close { all.leave() } }
                    all.notify(queue: .main) { c.resume() }
                }
            }
            await group.next(); group.cancelAll()
        }
        for gun in pretend { gun.unplug() }
        pretend.removeAll()
    }

    var powerShortcut: String? { offKey?.works == true ? GlobalKey.title : nil }

    /// Every gun at once.
    func turnGuns(on: Bool) { guns.forEach { $0.settings.on = on } }

    // MARK: Pictures

    private static let click: SystemSoundID? = {
        var id: SystemSoundID = 0; let file = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Shutter.aif"
        return AudioServicesCreateSystemSoundID(URL(fileURLWithPath: file) as CFURL, &id) == kAudioServicesNoError ? id : nil
    }()
    /// The sound of a camera, if this Mac has it and its sound effects are on.
    func shutter() { if !simulated, let id = Self.click { AudioServicesPlaySystemSound(id) } }
    /// Shows this picture in the Finder, or else the folder they're all in.
    func showPictures(_ file: URL? = nil) {
        if let file, FileManager.default.fileExists(atPath: file.path) { return NSWorkspace.shared.activateFileViewerSelecting([file]) }
        try? FileManager.default.createDirectory(at: album.folder, withIntermediateDirectories: true); NSWorkspace.shared.open(album.folder)
    }

    // MARK: Permissions

    func checkPermissions() {
        guard !simulated else { return }
        let now = Set(Permission.allCases.filter(\.isGranted)); guard now != granted else { return }
        appLog.notice("Allowed: \(now.map(\.key).sorted().joined(separator: ", "), privacy: .public)")
        granted = now; needsRelaunch.subtract(now); guns.forEach { $0.startCamera() }; refreshFeed()
    }
    /// macOS can keep giving a running app its old answer. A fresh copy of the app, gone in a moment, gets the real one.
    func askAfresh() async {
        guard !simulated, !asking, granted.count < Permission.allCases.count else { return }
        asking = true; let fresh = await Permission.askAfresh(); asking = false
        checkPermissions()
        guard let fresh else { return }
        let waiting = fresh.subtracting(granted); guard waiting != needsRelaunch else { return }
        appLog.notice("Allowed, but needs reopening: \(waiting.map(\.key).sorted().joined(separator: ", "), privacy: .public)")
        needsRelaunch = waiting
    }
    /// Quits the usual way, which switches every kick off, then opens this same copy again.
    func relaunch() {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open \"$2\"", "sh", String(getpid()), Bundle.main.bundlePath]
        guard (try? p.run()) != nil else { return }
        NSApp.terminate(nil)
    }
    func ask(_ p: Permission) {
        guard !simulated else { return }
        Task { if await !p.request(), !p.isGranted { NSWorkspace.shared.open(p.settingsURL) }; checkPermissions() }
    }

    // MARK: Screen

    var screen: NSScreen? { screens.first { $0.permanentID == settings.display } ?? screens.first }   // the first is always the main one
    /// The screens the guns can aim at.
    var aimScreens: [NSScreen] { settings.anyScreen ? screens : [screen].compactMap { $0 } }
    func screenName(_ id: CGDirectDisplayID) -> String? { screens.first { $0.displayID == id }?.localizedName }
    private func screensChanged() { screens = NSScreen.screens; overlay.use(aimScreens); refreshMarks(); usePointer(); feedDisplays = []; refreshFeed(again: true) }
    private func usePointer() {
        var b = Dictionary(screens.map { ($0.displayID, CGDisplayBounds($0.displayID)) }) { a, _ in a }
        if simulated { b = [TestScreen.page().screen: CGRect(x: 0, y: 0, width: 1920, height: 1080)] }
        pointer.use(b, doubleClick: NSEvent.doubleClickInterval)
    }

    /// `again` starts it afresh even if it's the same screens, or none.
    func refreshFeed(again: Bool = false) {
        guns.forEach { $0.refreshJob() }; refreshMarks()
        if !guns.contains(where: \.clicksFromApp) { pointer.reveal() }
        viewfinders.show(guns.filter { $0.takesPhotos && !$0.inBooth }, on: aimScreens.first, clearOfMarks: guns.contains(where: \.aims))
        guard !simulated else { return }
        let want = granted.contains(.screen) && guns.contains(where: \.needsScreen) ? aimScreens.map(\.displayID) : []
        guard again || want != feedDisplays else { return }
        feedDisplays = want
        let before = feedTask
        feedTask = Task {
            await before?.value
            guard !want.isEmpty, want == feedDisplays else { if feedDisplays.isEmpty { await feed.stop(); screenRunning = false }; return }
            do {
                let failed = try await feed.start(displays: want); screenRunning = true
                screenProblem = failed.isEmpty ? nil : "Can’t watch \(failed.map { screenName($0) ?? "a screen" }.formatted(.list(type: .and)))."
            } catch { feedStopped(error.localizedDescription) }
        }
    }
    private func feedStopped(_ why: String) {
        screenRunning = false; screenProblem = why; feedDisplays = []
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.refreshFeed() }
    }

    // MARK: Marks on the screens

    /// What to draw, and what the guns look for.
    var marks: ScreenMarks { trial ?? settings.marks }
    func noteUse(_ id: USBLocation) { inUse.insert(id) }
    func updateMarks(for g: GunSession, _ r: AimReading) {
        guard settings.showMarks == .whenNeeded, settings.marks != .none, trial == nil, !previewingMarks, screenRunning else { return }
        let used = inUse.remove(g.id) != nil
        let place = g.aims ? markRules[g.id, default: MarkRule()].update(r, inUse: used) : .nowhere
        if markPlaces[g.id] != place { markPlaces[g.id] = place; refreshMarks() }
    }
    /// The gun was turned off, so it doesn't need them any more.
    func stopMarks(for g: GunSession) { markRules[g.id] = nil; markPlaces[g.id] = nil; refreshMarks() }
    private func refreshMarks() {
        let everywhere = Set(aimScreens.map(\.displayID))
        var on = trial != nil || previewingMarks || settings.showMarks == .always && guns.contains(where: \.aims) ? everywhere : []
        for p in markPlaces.values { switch p { case .nowhere: break; case .everywhere: on = everywhere; case .only(let s): on.insert(s) } }
        overlay.show(marks, on: simulated ? [] : on, size: settings.markScale)
        guns.forEach { $0.look(for: marks, scale: settings.markScale, visible: !on.isEmpty) }
    }
}

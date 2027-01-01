import Foundation
import SindenGun

public enum GunMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case aim, pointerOnClick, controller, photos
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .aim: "Aim and click"
        case .pointerOnClick: "Pointer on click"
        case .controller: "Controller"
        case .photos: "Take pictures"
        }
    }
    /// Uses the camera and screen matching to track where the gun points and draw the crosshair.
    public var aims: Bool { self == .aim || self == .pointerOnClick }
    /// Drives the macOS pointer continuously through the gun's own HID mouse.
    public var movesPointer: Bool { self == .aim }
    /// Leaves the macOS pointer alone between clicks; the app moves it and clicks while a click button is held.
    public var clicksFromApp: Bool { self == .pointerOnClick }
    /// Routes gun positions to joystick axes (firmware 1.9+) so the gun's HID mouse leaves the pointer alone.
    public var usesJoystick: Bool { self != .aim }
    /// The gun’s camera is for taking pictures, and doesn’t look for a screen.
    public var takesPhotos: Bool { self == .photos }
}

public struct ModeSettings: Hashable, Codable, Sendable {
    /// One per `GunButton`, in its order.
    public var buttons: [ButtonSetting]
    /// Aim off the screen and pull the trigger. Nil leaves the trigger as it is.
    public var reload: ButtonSetting?

    public subscript(_ b: GunButton) -> ButtonSetting {
        get { buttons[b.rawValue] }
        set { buttons[b.rawValue] = newValue }
    }
    init(_ actions: [GunButton: ButtonAction], kick: Set<GunButton> = [.trigger], reload: ButtonSetting? = nil) {
        buttons = GunButton.allCases.map { ButtonSetting(actions[$0] ?? .nothing, kick: kick.contains($0)) }
        self.reload = reload
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        buttons = try c.decode([ButtonSetting].self, forKey: .buttons)
        guard buttons.count == GunButton.allCases.count else {
            throw DecodingError.dataCorruptedError(forKey: .buttons, in: c, debugDescription: "expected ten buttons")
        }
        reload = try c.decodeIfPresent(ButtonSetting.self, forKey: .reload)
    }

    private static let arrows: [GunButton: ButtonAction] = [.up: .key(.init(126)), .down: .key(.init(125)), .left: .key(.init(123)), .right: .key(.init(124))]
    public static let aimDefault = ModeSettings(arrows.merging([
        .trigger: .click(.left), .pump: .click(.right), .frontLeft: .click(.right), .frontRight: .click(.middle),
        .rearLeft: .key(.init(18)), .rearRight: .key(.init(23))]) { $1 })
    public static let controllerDefault = ModeSettings(arrows.merging([
        .trigger: .key(.init(49)), .pump: .key(.init(15)), .frontLeft: .key(.init(36)), .frontRight: .key(.init(53)),
        .rearLeft: .key(.init(18)), .rearRight: .key(.init(23))]) { $1 })
    public static let photosDefault = ModeSettings([.trigger: .photo], kick: [])
}

public struct GunSettings: Hashable, Codable, Sendable {
    public var name = "Gun"
    /// Off: it leaves the pointer alone, its buttons do nothing, it doesn't kick and its camera is off.
    public var on = true
    public var colour = 0
    /// A missing choice inherits the user's setting from before the two
    /// guns had independent crosshairs. Explicit None is a real choice.
    public var crosshairOverride: Crosshair?
    public var crosshairScale = 1.0
    public var showShotsOverride: Bool?
    public var mode = GunMode.aim
    public var aim = ModeSettings.aimDefault
    public var pointerOnClick = ModeSettings.aimDefault
    public var controller = ModeSettings.controllerDefault
    public var photos = ModeSettings.photosDefault
    /// The master switch. Off until the person turns it on.
    public var kickOn = false
    /// 0 to 100, over the range where the gun's kick actually changes.
    public var kickStrength = 60.0
    public var kickRepeat = false
    /// Lets the app set the camera's exposure as the light changes.
    public var autoExposure = true
    /// The exposure in tenths of a millisecond, when the app doesn't set it.
    public var exposure = AutoExposure.usual
    /// Photos only, in tenths of a millisecond. Nil follows the room light.
    public var photoExposure: Int?
    /// How much to squeeze positions towards the middle, if macOS trims the edges. 1 is none.
    public var edgeX = 1.0, edgeY = 1.0
    /// How far the sights point from where the camera looks, in fractions of the camera's picture. Added to the gun's own offset. Up and left are negative.
    public var sightX = 0.0, sightY = 0.0
    public var smoothing = Smoothing.little
    /// The bit each button reports, if this gun's order differs.
    public var slots: [UInt8]?
    /// The direction of the gun's stored barrel offset. To be confirmed on a real gun.
    public var boreSignX = 1.0, boreSignY = 1.0
    /// Overrides for the camera board, nil to go by its name.
    public var upsideDown: Bool?
    public var lens: Double?

    /// The furthest the sights can be set from the camera.
    public static let sightRange = 0.25
    public init() {}

    public var current: ModeSettings {
        get {
            switch mode {
            case .aim: aim
            case .pointerOnClick: pointerOnClick
            case .controller: controller
            case .photos: photos
            }
        }
        set {
            switch mode {
            case .aim: aim = newValue
            case .pointerOnClick: pointerOnClick = newValue
            case .controller: controller = newValue
            case .photos: photos = newValue
            }
        }
    }

    /// Settings files from older versions may lack newer fields. Those keep their defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self); let d = GunSettings()
        func get<T: Decodable>(_ k: CodingKeys, _ v: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? v }
        name = get(.name, d.name); on = get(.on, true); colour = get(.colour, d.colour); mode = get(.mode, d.mode)
        crosshairScale = max(0.25, min(1, get(.crosshairScale, 1.0)))
        crosshairOverride = try? c.decodeIfPresent(Crosshair.self, forKey: .crosshairOverride)
        showShotsOverride = try? c.decodeIfPresent(Bool.self, forKey: .showShotsOverride)
        aim = get(.aim, d.aim); pointerOnClick = get(.pointerOnClick, d.pointerOnClick); controller = get(.controller, d.controller); photos = get(.photos, d.photos)
        kickOn = get(.kickOn, false); kickStrength = get(.kickStrength, d.kickStrength); kickRepeat = get(.kickRepeat, false)
        autoExposure = get(.autoExposure, true); exposure = get(.exposure, d.exposure); if exposure == 78 { exposure = 83 }     // the usual one until December 2026
        photoExposure = (try? c.decode(Int.self, forKey: .photoExposure)).map(PhotoExposure.bounded)
        edgeX = get(.edgeX, 1); edgeY = get(.edgeY, 1)
        sightX = get(.sightX, 0); sightY = get(.sightY, 0); smoothing = get(.smoothing, d.smoothing)
        slots = (try? c.decodeIfPresent([UInt8].self, forKey: .slots)) ?? nil
        if slots?.count != GunButton.allCases.count { slots = nil }
        boreSignX = get(.boreSignX, 1); boreSignY = get(.boreSignY, 1)
        upsideDown = (try? c.decodeIfPresent(Bool.self, forKey: .upsideDown)) ?? nil
        lens = (try? c.decodeIfPresent(Double.self, forKey: .lens)) ?? nil
    }

    /// These settings with everything the gun never hears about left out, to tell when it needs telling.
    public var forGun: GunSettings {
        var s = self; let d = GunSettings()
        s.crosshairOverride = nil; s.showShotsOverride = nil; s.crosshairScale = 1; s.photoExposure = nil
        s.name = d.name; s.colour = 0; s.exposure = d.exposure; s.autoExposure = d.autoExposure; s.edgeX = 1; s.edgeY = 1; s.sightX = 0; s.sightY = 0; s.smoothing = d.smoothing; s.boreSignX = 1; s.boreSignY = 1; s.upsideDown = nil; s.lens = nil
        return s
    }

    /// What the gun itself should send for one button in the current mode.
    public func gunMapping(for setting: ButtonSetting) -> SGMapping {
        let kick: Int32 = setting.kick ? 1 : 0
        if mode.clicksFromApp, case .click = setting.action {
            return SGMapping(action: 0, modifier: 0, kick: kick)
        }
        return setting.action.onGun(kick: setting.kick) ?? SGMapping(action: 0, modifier: 0, kick: kick)
    }

    /// The whole set-up the gun is sent for the current mode.
    public var gunConfig: SGConfig {
        var c = sg_default_config()
        withUnsafeMutableBytes(of: &c.button) { raw in
            let slot = raw.bindMemory(to: SGMapping.self)
            for b in GunButton.allCases {
                slot[b.rawValue] = gunMapping(for: current[b])
            }
        }
        c.kick_enabled = kickOn ? 1 : 0
        c.kick_strength = Int32((min(max(kickStrength, 0), 100) * 0.4).rounded())   // measured: the kick is at its fullest at 40% of the gun's scale
        c.kick_repeat = kickRepeat ? 1 : 0
        c.joystick = mode.usesJoystick ? 1 : 0
        return c
    }
}

public struct AppSettings: Hashable, Codable, Sendable {
    /// When the marks show.
    public enum MarkTiming: String, Codable, Sendable, CaseIterable, Identifiable {
        case whenNeeded, always
        public var id: String { rawValue }
        public var title: String { switch self { case .whenNeeded: "When needed"; case .always: "Always" } }
    }
    public var guns: [String: GunSettings] = [:]
    /// Aim at whichever screen the gun points to, rather than only at `display`.
    public var anyScreen = true
    /// The one display the guns aim at, by its permanent ID. Nil is the main display.
    public var display: String?
    /// What to draw on the screens for the guns to find.
    public var marks = ScreenMarks.targets
    /// Fraction of the standard width. Older profiles keep their exact layout.
    public var markScale = 1.0
    public var showMarks = MarkTiming.whenNeeded
    public var crosshair = Crosshair.classic
    /// Marks where each shot landed, for a moment.
    public var showShots = false
    private enum OldKeys: String, CodingKey { case crosshairs, blocks }
    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guns = try c.decodeIfPresent([String: GunSettings].self, forKey: .guns) ?? [:]
        anyScreen = try c.decodeIfPresent(Bool.self, forKey: .anyScreen) ?? true
        display = try c.decodeIfPresent(String.self, forKey: .display)
        let old = try? decoder.container(keyedBy: OldKeys.self)
        // Before there was a choice of marks, there were only white blocks: never, whenNeeded or always.
        let blocks = (try? old?.decodeIfPresent(String.self, forKey: .blocks)) ?? nil
        marks = ((try? c.decodeIfPresent(ScreenMarks.self, forKey: .marks)) ?? nil) ?? (blocks == "never" ? .none : .targets)
        let size = (try? c.decode(Double.self, forKey: .markScale)) ?? 1
        markScale = size.isFinite ? min(1, max(ScreenMarks.minimumScale, size)) : 1
        showMarks = ((try? c.decodeIfPresent(MarkTiming.self, forKey: .showMarks)) ?? nil) ?? (blocks == "always" ? .always : .whenNeeded)
        // Before there was a choice, this was only on or off.
        let shown = (try? old?.decodeIfPresent(Bool.self, forKey: .crosshairs)) ?? nil
        crosshair = ((try? c.decodeIfPresent(Crosshair.self, forKey: .crosshair)) ?? nil) ?? (shown == false ? .none : .classic)
        showShots = ((try? c.decodeIfPresent(Bool.self, forKey: .showShots)) ?? nil) ?? false
    }
}

public struct SettingsStore: Sendable {
    public let file: URL
    public init(folder: URL) { file = folder.appendingPathComponent("settings.json") }
    public func load() -> AppSettings {
        guard let data = try? Data(contentsOf: file) else { return AppSettings() }
        do { return try JSONDecoder().decode(AppSettings.self, from: data) } catch {
            // Never overwrite settings we couldn't read.
            try? FileManager.default.moveItem(at: file, to: file.deletingPathExtension().appendingPathExtension("unreadable-\(Int(Date().timeIntervalSince1970)).json"))
            return AppSettings()
        }
    }
    public func save(_ s: AppSettings) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try e.encode(s).write(to: file, options: .atomic)
    }
}

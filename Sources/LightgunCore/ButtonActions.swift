import Foundation
import SindenGun

/// The gun's ten controls, in the gun's own order.
public enum GunButton: Int, CaseIterable, Codable, Sendable, Identifiable {
    case trigger, frontLeft, rearLeft, frontRight, rearRight, up, down, left, right, pump
    public var id: Int { rawValue }
    public var isDPad: Bool { (Self.up.rawValue...Self.right.rawValue).contains(rawValue) }
    public var title: String {
        switch self {
        case .trigger: "Trigger"
        case .frontLeft: "Front left"
        case .rearLeft: "Rear left"
        case .frontRight: "Front right"
        case .rearRight: "Rear right"
        case .up: "D-pad up"
        case .down: "D-pad down"
        case .left: "D-pad left"
        case .right: "D-pad right"
        case .pump: "Pump"
        }
    }
    /// The order that reads best in a list.
    public static let display: [GunButton] = [.trigger, .pump, .frontLeft, .frontRight, .rearLeft, .rearRight, .up, .down, .left, .right]
}

public struct Modifiers: OptionSet, Hashable, Codable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let control = Modifiers(rawValue: 1), option = Modifiers(rawValue: 2)
    public static let shift = Modifiers(rawValue: 4), command = Modifiers(rawValue: 8)
    public var symbols: String {
        [(Modifiers.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")].filter { contains($0.0) }.map(\.1).joined()
    }
}

/// A key by its position on the keyboard, with modifiers.
public struct KeyStroke: Hashable, Codable, Sendable {
    public var keyCode: UInt16
    public var modifiers: Modifiers
    public init(_ keyCode: UInt16, _ modifiers: Modifiers = []) { self.keyCode = keyCode; self.modifiers = modifiers }
    public var title: String { modifiers.symbols + (Self.keys[keyCode]?.name ?? "Key \(keyCode)") }

    /// macOS key code: what to call it, and what the gun sends to type it.
    static let keys: [UInt16: (name: String, gun: UInt8)] = {
        var k: [UInt16: (String, UInt8)] = [:]
        let typed: [(UInt16, Character)] = [
            (0, "a"), (1, "s"), (2, "d"), (3, "f"), (4, "h"), (5, "g"), (6, "z"), (7, "x"), (8, "c"), (9, "v"), (11, "b"), (12, "q"),
            (13, "w"), (14, "e"), (15, "r"), (16, "y"), (17, "t"), (18, "1"), (19, "2"), (20, "3"), (21, "4"), (22, "6"), (23, "5"),
            (24, "="), (25, "9"), (26, "7"), (27, "-"), (28, "8"), (29, "0"), (30, "]"), (31, "o"), (32, "u"), (33, "["), (34, "i"),
            (35, "p"), (37, "l"), (38, "j"), (39, "'"), (40, "k"), (41, ";"), (42, "\\"), (43, ","), (44, "/"), (45, "n"), (46, "m"),
            (47, "."), (50, "`")]
        for (code, c) in typed { k[code] = (c.uppercased(), c.asciiValue!) }
        k[49] = ("Space", 32)
        k[36] = ("Return", 176); k[53] = ("Escape", 177); k[51] = ("Delete", 178); k[48] = ("Tab", 179)
        k[115] = ("Home", 210); k[116] = ("Page up", 211); k[117] = ("Forward delete", 212); k[119] = ("End", 213); k[121] = ("Page down", 214)
        k[124] = ("→", 215); k[123] = ("←", 216); k[125] = ("↓", 217); k[126] = ("↑", 218)
        for (i, code) in [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111].enumerated() { k[UInt16(code)] = ("F\(i + 1)", UInt8(194 + i)) }
        return k
    }()
}

public enum ButtonAction: Hashable, Codable, Sendable {
    public enum Click: String, Codable, Sendable, CaseIterable { case left, right, middle }
    case nothing
    case click(Click)
    case key(KeyStroke)
    /// Takes a picture with the gun’s camera. Only in the mode for that.
    case photo

    public var title: String {
        switch self {
        case .nothing: "Nothing"
        case .click(.left): "Left click"
        case .click(.right): "Right click"
        case .click(.middle): "Middle click"
        case .key(let k): k.title
        case .photo: "Take a picture"
        }
    }

    /// What the gun can do by itself. Nil when the app has to press the shortcut instead.
    func onGun(kick: Bool) -> SGMapping? {
        func map(_ action: Int, _ modifier: Int = 0) -> SGMapping { SGMapping(action: UInt8(action), modifier: UInt8(modifier), kick: kick ? 1 : 0) }
        switch self {
        case .nothing, .photo: return map(0)       // the app takes the picture
        case .click(.left): return map(Int(SG_MOUSE_LEFT))
        case .click(.right): return map(Int(SG_MOUSE_RIGHT))
        case .click(.middle): return map(Int(SG_MOUSE_MIDDLE))
        case .key(let k):
            guard let key = KeyStroke.keys[k.keyCode] else { return nil }
            switch k.modifiers {
            case []: return map(Int(key.gun))
            case .control: return map(Int(key.gun), Int(SG_MOD_CONTROL))
            case .shift: return map(Int(key.gun), Int(SG_MOD_SHIFT))
            case .option: return map(Int(key.gun), Int(SG_MOD_OPTION))
            case .command: return map(Int(key.gun), Int(SG_MOD_COMMAND))
            default: return nil
            }
        }
    }
    /// True for shortcuts that need permission, because the app presses them.
    public var needsApp: Bool { onGun(kick: false) == nil }
}

public struct ButtonSetting: Hashable, Codable, Sendable {
    public var action: ButtonAction
    public var kick: Bool
    public init(_ action: ButtonAction, kick: Bool = false) { self.action = action; self.kick = kick }
}

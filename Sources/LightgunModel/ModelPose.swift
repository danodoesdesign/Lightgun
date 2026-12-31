import Foundation
import LightgunCore
import simd

/// A counter per switch retains even a tap that begins and ends between
/// two SwiftUI updates. A newly opened viewer starts with the held set only.
public struct GunInputs: Equatable, Sendable {
    public private(set) var held: Set<GunButton> = []
    private(set) var presses = Array(repeating: UInt64.zero, count: GunButton.allCases.count)

    public init() {}

    public mutating func report(_ buttons: Set<GunButton>) {
        for b in buttons.subtracting(held) { presses[b.rawValue] &+= 1 }
        held = buttons
    }

    public func pressed(since previous: GunInputs) -> [GunButton] {
        GunButton.display.filter { presses[$0.rawValue] != previous.presses[$0.rawValue] }
    }

    public var description: String {
        GunButton.display.filter(held.contains).map(\.title).joined(separator: " + ")
    }
}

/// All ten switches are digital. The pump travels about one third of the
/// spacing between the two round buttons in the side-on reference.
struct SwitchTravel {
    var level: Float = 0
    init(level: Float = 0) { self.level = level }
    private var peakUntil = -Double.infinity

    mutating func tap(at time: Double) { peakUntil = time + 0.085 }

    mutating func step(held: Bool, time: Double, dt: Float, reduced: Bool) -> Bool {
        let down = held || time < peakUntil
        if reduced {
            level = down ? 1 : 0
        } else {
            let change = dt / (down ? 0.052 : 0.095)
            level = min(1, max(0, level + (down ? change : -change)))
        }
        return !held && down || level != (down ? 1 : 0)
    }
}

extension simd_float4x4 {
    init(translation p: SIMD3<Float>) {
        self = matrix_identity_float4x4
        columns.3 = SIMD4(p, 1)
    }

    func point(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let v = self * SIMD4(p, 1)
        return SIMD3(v.x, v.y, v.z)
    }
}

/// Positions, normals, animation and hit testing use the same model space.
public struct ModelPose: Sendable {
    public var orientation: simd_quatf
    public var lift: Float = 0
    var levels = Array(repeating: Float.zero, count: GunButton.allCases.count)
    var reduced = false

    public init(orientation: simd_quatf = ModelPose.home, held: Set<GunButton> = []) {
        self.orientation = orientation
        for b in held { levels[b.rawValue] = 1 }
    }

    static let x = SIMD3<Float>(1, 0, 0), y = SIMD3<Float>(0, 1, 0), z = SIMD3<Float>(0, 0, 1)
    public static let home = display(yaw: 0.51)
    public static let reverse = display(yaw: .pi - 0.51)

    public static func display(yaw: Float) -> simd_quatf {
        simd_quatf(angle: 0.165, axis: x)
            * simd_quatf(angle: yaw, axis: y)
    }

    /// Raise the muzzle in local space before the turntable or a drag.
    /// Drawing and picking must use the same orientation at any angle.
    public func raised(by elevation: Float) -> Self {
        guard elevation != 0 else { return self }
        var result = self
        result.orientation *= simd_quatf(angle: -elevation, axis: Self.z)
        return result
    }

    /// A drag is measured in the plane of the display. No pole or angle
    /// limits, even after a complete revolution about either axis.
    public mutating func drag(dx: Float, dy: Float, diameter: Float) {
        let axis = SIMD3(-dy, dx, 0)
        let length = simd_length(axis)
        guard length > 0, diameter > 0 else { return }
        let turn = simd_quatf(angle: .pi * length / diameter, axis: axis / length)
        orientation = simd_normalize(turn * orientation)
    }

    func transform(_ b: GunButton) -> simd_float4x4 {
        let t = reduced ? 0 : levels[b.rawValue]
        guard t > 0 else { return matrix_identity_float4x4 }
        switch b {
        case .trigger:
            let pivot = SIMD3<Float>(36, 12, 0)
            let turn = simd_float4x4(simd_quatf(angle: t * 0.251, axis: Self.z))
            return simd_float4x4(translation: pivot) * turn * simd_float4x4(translation: -pivot)
        case .pump:
            return simd_float4x4(translation: SIMD3(9.4 * t, 0, 0))
        case .frontLeft, .rearLeft:
            return simd_float4x4(translation: SIMD3(0, 0, -1.32 * t))
        case .frontRight, .rearRight:
            return simd_float4x4(translation: SIMD3(0, 0, 1.32 * t))
        case .up, .down, .left, .right:
            let pivot = SIMD3<Float>(-7.77, 18.2, 16)
            let axis: SIMD3<Float> = switch b {
            case .up: -Self.x
            case .down: Self.x
            case .left: -Self.y
            default: Self.y
            }
            let turn = simd_float4x4(simd_quatf(angle: t * 0.14, axis: axis))
            return simd_float4x4(translation: pivot) * turn * simd_float4x4(translation: -pivot)
        }
    }
}

struct ModelMotion {
    private(set) var pose: ModelPose
    private var switches = Array(repeating: SwitchTravel(), count: GunButton.allCases.count)
    private var inputs = GunInputs()
    private var preview: GunButton?
    private var time: Double = 0
    private var phase: Float = 0
    private var from: simd_quatf?
    private var manual = false
    private var target = ModelPose.home
    private var transitionStart: Double = 0
    private(set) var playing = true
    var reduced = false
    var hovering = false

    init(facingRight: Bool = false) {
        pose = ModelPose(orientation: facingRight ? ModelPose.reverse : ModelPose.home)
        phase = facingRight ? .pi : 0
    }

    mutating func report(_ new: GunInputs, preview: GunButton?, visible: Bool) {
        for b in GunButton.allCases {
            let i = b.rawValue
            if !visible {
                switches[i] = SwitchTravel(level: new.held.contains(b) || b == preview ? 1 : 0)
                pose.levels[i] = switches[i].level
            } else if inputs.presses[i] != new.presses[i] || b == preview && b != self.preview {
                switches[i].tap(at: time)
            }
        }
        inputs = new
        self.preview = preview
    }

    mutating func drag(dx: Float, dy: Float, diameter: Float) {
        playing = false
        manual = true
        from = nil
        pose.drag(dx: dx, dy: dy, diameter: diameter)
    }

    mutating func turn(to destination: simd_quatf, play: Bool) {
        manual = !play
        transitionStart = time
        target = destination
        from = reduced ? nil : pose.orientation
        if reduced { pose.orientation = destination }
        playing = play
    }

    mutating func play(_ on: Bool) {
        if on && !playing && manual {
            phase = pose.orientation.act(ModelPose.z).z < 0 ? .pi : 0
            turn(to: phase == 0 ? ModelPose.home : ModelPose.reverse, play: true)
        } else {
            if !on && from != nil { manual = true }
            playing = on
            from = nil
        }
    }

    /// Wait on the display link only while there is work. No timers for a
    /// resting view, a held switch, or an idle window with Reduce Motion.
    mutating func step(_ seconds: Double) -> Bool {
        let dt = Float(min(0.05, max(0, seconds)))
        time += Double(dt)
        pose.reduced = reduced
        var moving = false
        if let from {
            let t = reduced ? 1 : min(Float(time - transitionStart) / 0.36, 1)
            pose.orientation = simd_slerp(from, target, t * t * (3 - 2 * t))
            if t >= 1 { self.from = nil }
            moving = true
        } else if playing && !reduced && !hovering && preview == nil && inputs.held.isEmpty {
            // Linger when a full side is showing, turn faster end-on.
            phase = (phase + dt * (2 * .pi / 21)).truncatingRemainder(dividingBy: 2 * .pi)
            let yaw = phase + 0.51 * cos(phase) - 0.21 * sin(2 * phase)
            pose.orientation = ModelPose.display(yaw: yaw)
            pose.lift = 0.012 * sin(phase * 4)
            moving = true
        }
        for b in GunButton.allCases {
            let i = b.rawValue
            let held = inputs.held.contains(b) || preview == b
            let active = switches[i].step(held: held, time: time, dt: dt, reduced: reduced)
            pose.levels[i] = switches[i].level
            moving = moving || active
        }
        return moving
    }
}

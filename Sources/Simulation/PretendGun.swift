import CryptoKit
import Foundation
import LightgunCore

/// A pretend gun on a pseudo terminal. It answers like the real one, as far as the notes describe it,
/// and freezes if it's sent settings too fast, which is what the real one does.
public final class PretendGun: @unchecked Sendable {
    public struct State: Sendable {
        public var map: [UInt8: UInt8] = [:], greeted = false, streaming = false, reports = false, joystick = false, frozen = false
        public var kickOn = false, kickEverOn = false, kickFlags: [UInt8: [UInt8]] = [:], strength: UInt8 = 0, kicksAsked = 0
        public var positions: [(x: Double, y: Double, time: Double)] = [], bad = 0, configured = 0
    }
    public let path: String
    private let master: Int32, slave: Int32
    private let lock = NSLock()
    private var s = State(), stop = false, lastSetting = 0.0
    private let id: [UInt8], firmware: (UInt8, UInt8)
    public var state: State { lock.withLock { s } }

    public init(id: [UInt8] = [0, 9, 4, 2], firmware: (UInt8, UInt8) = (1, 9)) {
        self.id = id; self.firmware = firmware
        master = posix_openpt(O_RDWR | O_NOCTTY); grantpt(master); unlockpt(master)
        path = String(cString: ptsname(master))
        slave = Darwin.open(path, O_RDWR | O_NOCTTY)     // keeps the line up between users
        var t = termios(); tcgetattr(slave, &t); cfmakeraw(&t); tcsetattr(slave, TCSANOW, &t)
        _ = fcntl(master, F_SETFL, O_NONBLOCK)
        Thread.detachNewThread { [self] in run() }
    }
    public func unplug() { lock.withLock { stop = true } }
    public func freeze() { lock.withLock { s.frozen = true } }

    /// Presses exactly these buttons.
    public func press(_ first: UInt8, _ second: UInt8 = 0) { if state.reports { say([0xFE, first, second, 0x96]) } }
    private func say(_ b: [UInt8]) { _ = write(master, b, b.count) }

    private func read(_ n: Int) -> [UInt8]? {
        var out: [UInt8] = []
        while out.count < n {
            if lock.withLock({ stop }) { return nil }
            if lock.withLock({ s.frozen }) { usleep(5000); continue }
            var b = [UInt8](repeating: 0, count: n - out.count)
            let k = Darwin.read(master, &b, b.count)
            if k > 0 { out += b[0..<k] } else { usleep(200) }
        }
        return out
    }

    private func run() {
        while let f = read(7) {
            guard f[0] == 0xAA, f[6] == 0xBB else { lock.withLock { s.bad += 1 }; continue }
            switch f[1] {
            case 110: guard let nonce = read(32) else { return }; say(Array(SHA256.hash(data: nonce + HandshakePhrases.gun)))
            case 109:
                let ask = (0..<32).map { _ in UInt8.random(in: 0...255) }; say(ask)
                guard let answer = read(32) else { return }
                let ok = answer == Array(SHA256.hash(data: ask + HandshakePhrases.host)); lock.withLock { s.greeted = ok }
                say(Array((ok ? "true\n" : "nope\n").utf8))
            case 101: say([firmware.0, firmware.1])
            case 104: say([0x28, 0x59])     // 3.29%
            case 105: say([0x27, 0x55])     // 0.69%
            case 111: say(id)
            default: lock.withLock { note(f) }
            }
            if [167, 171, 172].contains(f[1]) { say([1, 2]) }
        }
        close(slave); close(master)
    }

    private func note(_ f: [UInt8]) {
        switch f[1] {
        case 40: s.positions.append((Double(Int(f[2]) << 8 | Int(f[3])) / 32767, Double(Int(f[4]) << 8 | Int(f[5])) / 32767, hostTime()))
        case 50: s.reports = true
        case 51: s.reports = false
        case 60:
            let t = hostTime(); if t - lastSetting < 0.001 { s.frozen = true }; lastSetting = t
            s.map[f[3]] = f[5]; if f[3] == 140 { s.configured += 1 }
        case 121: s.streaming = true
        case 161: s.kickOn = f[2] != 0; if s.kickOn { s.kickEverOn = true }
        case 164, 165: s.kickFlags[f[1]] = Array(f[2...5])
        case 168: s.kicksAsked += 1
        case 172: s.strength = f[2]
        case 182: s.joystick = f[2] != 0
        default: break
        }
    }
}

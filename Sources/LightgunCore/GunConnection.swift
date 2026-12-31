import Foundation
import SindenGun
import os

let log = Logger(subsystem: "design.dano.lightgun", category: "gun")

/// Talks to one gun. Everything happens on its own queue, never the main thread.
public final class GunConnection: @unchecked Sendable {
    public struct Info: Sendable, Equatable {
        public var id: String, major: Int, minor: Int
        /// The barrel's offset from the camera, in percent of the picture.
        public var boreX: Double, boreY: Double
        public var firmware: String { "\(major).\(minor)" }
    }
    public enum Event: Sendable {
        case identified(Info)          // now send `apply`
        case ready
        case buttons(Set<GunButton>, first: UInt8, second: UInt8)
        /// `canRetry` is false when only a replug helps.
        case failed(String, canRetry: Bool)
    }

    private let queue: DispatchQueue
    private let path: String
    private let onEvent: @Sendable (Event) -> Void
    private var gun: OpaquePointer?
    private var timer: DispatchSourceTimer?
    private var started = false, dead = false, misses = 0, tick = 0
    private var lastSent = (x: 0.5, y: 0.5), lastSentAt = 0.0
    private var useCentre = false
    private var swap: (mapping: SGMapping, pumpKick: Bool, step: Int)?

    private let slot = OSAllocatedUnfairLock<(x: Double, y: Double)?>(initialState: nil)

    public init(path: String, onEvent: @escaping @Sendable (Event) -> Void) {
        self.path = path; self.onEvent = onEvent
        queue = DispatchQueue(label: "lightgun.gun", qos: .userInteractive)
    }

    /// Opens the port and gets to know the gun. The gun needs 2 seconds after it's plugged in.
    public func open(after delay: Double = 2) {
        queue.asyncAfter(deadline: .now() + delay) { [self] in open(triesLeft: 2) }
    }

    private func open(triesLeft: Int) {
        guard !dead, gun == nil else { return }
        _ = HandshakePhrases.install
        var g: OpaquePointer?
        var status = sg_open(path, &g)
        if status == SG_OK, let g {
            status = sg_handshake(g)
            var major: Int32 = 0, minor: Int32 = 0, bx = 0.0, by = 0.0
            var id = [CChar](repeating: 0, count: 65)
            if status == SG_OK { status = sg_firmware(g, &major, &minor) }
            if status == SG_OK {
                // Neither of these is worth giving up over.
                if sg_unique_id(g, &id) != SG_OK { log.error("the gun gave no ID") }
                if sg_bore(g, &bx, &by) != SG_OK { bx = 0; by = 0 }
                gun = g
                let name = String(cString: id)
                onEvent(.identified(Info(id: name.isEmpty ? "unknown" : name, major: Int(major), minor: Int(minor), boreX: bx, boreY: by)))
                return
            }
            sg_close(g)
        }
        log.error("opening \(self.path, privacy: .public) failed: \(status.rawValue)")
        // Only an open that failed is safe to repeat. A gun that went quiet mid-handshake needs a replug.
        if status == SG_ERR_OPEN, triesLeft > 0 {
            queue.asyncAfter(deadline: .now() + 1) { [self] in open(triesLeft: triesLeft - 1) }
        } else { fail(status, canRetry: status == SG_ERR_OPEN) }
    }

    private static func explain(_ s: SGStatus) -> String {
        switch s {
        case SG_ERR_OPEN: "Another app is using this gun. Quit it, then unplug the gun and plug it back in."
        case SG_ERR_NOT_READING, SG_ERR_TIMEOUT: "The gun stopped answering. Unplug it and plug it back in."
        case SG_ERR_NOT_A_GUN, SG_ERR_REFUSED: "This gun didn’t accept the app’s greeting, so it can’t be used."
        default: "The connection to the gun was lost. Unplug it and plug it back in."
        }
    }

    /// Sends the gun its buttons and kick settings. Takes about a second, because the gun can't take them any faster.
    public func apply(_ config: SGConfig, slots: [UInt8]?, holdCentre: Bool) {
        queue.async { [self] in
            guard let gun, !dead else { return }
            swap = nil; useCentre = holdCentre
            let order = slots ?? [0, 2, 4, 3, 5, 16, 17, 18, 19, 1]
            sg_set_slots(gun, order)
            var c = config
            var status = sg_configure(gun, &c)
            if status == SG_OK, !started { status = sg_start(gun); started = status == SG_OK }
            guard status == SG_OK else { return fail(status) }
            report(force: true)
            if timer == nil { run() }
            onEvent(.ready)
        }
    }

    private func run() {
        let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(4), leeway: .milliseconds(1))
        t.setEventHandler { [weak self] in self?.beat() }
        t.resume(); timer = t
    }

    private func beat() {
        guard let gun, !dead else { return }
        report(force: false)
        tick += 1
        let now = hostTime()
        if let s = swap, tick % 4 == 0 {
            var m = s.mapping
            check(sg_swap_trigger(gun, Int32(s.step), &m, s.pumpKick ? 1 : 0))
            swap = s.step + 1 < SG_SWAP_STEPS ? (s.mapping, s.pumpKick, s.step + 1) : nil
        } else if now - lastSentAt > 0.0155 {
            // The gun only reports buttons while positions keep arriving.
            send(useCentre ? (0.5, 0.5) : lastSent)
        }
    }

    private func report(force: Bool) {
        guard let gun else { return }
        var b = SGButtons(), first: UInt8 = 0, second: UInt8 = 0
        var again = true, once = force
        while again || once {
            again = sg_poll(gun, &b) != 0
            guard again || once else { break }
            once = false
            let down = withUnsafeBytes(of: &b.down) { raw in
                let v = raw.bindMemory(to: Int32.self); return Set(GunButton.allCases.filter { v[$0.rawValue] != 0 })
            }
            sg_raw_buttons(gun, &first, &second)
            onEvent(.buttons(down, first: first, second: second))
        }
    }

    private func send(_ p: (x: Double, y: Double)) {
        guard let gun, !dead else { return }
        if !useCentre { lastSent = p }
        lastSentAt = hostTime()
        check(sg_position(gun, p.x, p.y))
    }

    private func check(_ s: SGStatus) {
        if s == SG_OK { misses = 0; return }
        misses += 1
        if s == SG_ERR_IO || misses > 6 { fail(s) }   // about a second of silence
    }

    private func fail(_ status: SGStatus, canRetry: Bool = true) {
        guard !dead else { return }
        log.error("lost \(self.path, privacy: .public): \(status.rawValue), after \(self.started ? "running" : "opening", privacy: .public)")
        dead = true; timer?.cancel(); timer = nil
        shut(); onEvent(.failed(Self.explain(status), canRetry: canRetry))
    }

    /// Where the gun is aiming, 0 to 1. Only the newest position is ever waiting.
    public func aim(x: Double, y: Double) {
        let waiting = slot.withLock { s in defer { s = (x, y) }; return s != nil }
        guard !waiting else { return }
        queue.async { [self] in
            guard let p = slot.withLock({ s in defer { s = nil }; return s }), started, !useCentre else { return }
            send(p)
        }
    }

    /// Changes only what the trigger does, while the gun runs.
    func swapTrigger(to mapping: SGMapping, pumpKick: Bool) {
        queue.async { [self] in if started { swap = (mapping, pumpKick, 0) } }
    }

    public func kick() {
        queue.async { [self] in if let gun, !dead { check(sg_kick(gun, hostTime())) } }
    }

    /// Switches the kick off and lets go of the gun. `done` always runs, even if the gun has frozen.
    public func close(done: (@Sendable () -> Void)? = nil) {
        queue.async { [self] in
            timer?.cancel(); timer = nil
            if let gun, !dead { sg_kick_off(gun) }
            dead = true; shut(); done?()
        }
    }

    /// Closing a frozen gun can hang inside macOS, so it gets a thread it can keep.
    private func shut() {
        guard let g = gun else { return }
        gun = nil
        nonisolated(unsafe) let handle = g
        Thread.detachNewThread { sg_close(handle) }
    }
}

/// Seconds on the clock macOS stamps camera and screen pictures with.
@inline(__always) public func hostTime() -> Double {
    Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) * 1e-9
}

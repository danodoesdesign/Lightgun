import AppKit
import LightgunCore
import SwiftUI
import os

/// A see-through panel, over the whole display or part of it, that ignores the mouse and never takes focus.
final class OverlayPanel: NSPanel {
    convenience init(screen: NSScreen) { self.init(frame: screen.frame) }
    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false; backgroundColor = .clear; hasShadow = false; ignoresMouseEvents = true; hidesOnDeactivate = false
        level = .screenSaver; isReleasedWhenClosed = false; animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let v = NSView(frame: NSRect(origin: .zero, size: frame.size)); v.wantsLayer = true; contentView = v
        setFrame(frame, display: false)
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// What's drawn over every screen the guns can aim at.
@MainActor final class Overlays {
    private var markSize = 1.0
    private var all: [CGDirectDisplayID: Overlay] = [:], marks = ScreenMarks.none, marked: Set<CGDirectDisplayID> = [], text: String?
    /// Keeps the target and the crosshairs off the screens, for checks.
    var hidesTarget = false, hidesCrosshairs = false
    /// When each crosshair was last put somewhere.
    private var moved: [String: Double] = [:], check: Timer?

    func use(_ screens: [NSScreen]) {
        for (id, o) in all where !screens.contains(where: { $0.displayID == id }) { o.use(nil, number: 0); all[id] = nil }
        for (i, s) in screens.enumerated() {
            if let o = all[s.displayID] { o.use(s, number: i); continue }
            let o = Overlay(); all[s.displayID] = o; o.use(s, number: i); if !hidesTarget { o.showTarget(text) }
        }
        show(marks, on: marked, size: markSize)
    }
    /// Puts the marks on these screens and takes them off the others.
    func show(_ m: ScreenMarks, on screens: Set<CGDirectDisplayID>, size: Double = 1) {
        marks = m; marked = screens; markSize = size
        for (id, o) in all { o.show(screens.contains(id) ? m : .none, size: size) }
    }
    func showTarget(_ t: String?) { text = t; if !hidesTarget { all.values.forEach { $0.showTarget(t) } } }
    /// `at` is 0 to 1 across that screen from the top left. Nil hides the crosshair.
    func crosshair(_ id: String, at p: (x: Double, y: Double)?, on screen: CGDirectDisplayID, design: Crosshair, colour: NSColor, size: Double = 1) {
        for (d, o) in all { o.crosshair(id, at: d == screen ? p : nil, design: design, colour: colour, size: size, hidden: hidesCrosshairs) }
        moved[id] = p == nil || design == .none ? nil : hostTime(); checkForStalls()
    }
    /// A camera that stalls doesn't say so, and its crosshair would be left where the gun last aimed. So one that hasn't moved for a few pictures is hidden.
    private func checkForStalls() {
        guard check == nil, !moved.isEmpty else { return }
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in MainActor.assumeIsolated {
            guard let self else { return }
            let now = hostTime()
            for (id, t) in self.moved where now - t > 0.15 { self.all.values.forEach { $0.hideCrosshair(id) }; self.moved[id] = nil }
            if self.moved.isEmpty { self.check?.invalidate(); self.check = nil }
        } }
        RunLoop.main.add(t, forMode: .common); check = t        // also while a menu is open
    }
    /// Marks where a gun's shot landed, for a moment.
    func shot(_ id: String, at p: (x: Double, y: Double), on screen: CGDirectDisplayID, colour: NSColor) {
        for (d, o) in all { if d == screen { o.shot(id, at: p, colour: colour, hidden: hidesCrosshairs) } else { o.removeShot(id) } }
    }
    /// What's drawn for a gun right now, for checks.
    func shown(_ id: String) -> (design: Crosshair, colour: CGColor, at: CGPoint)? { all.values.lazy.compactMap { $0.shown(id) }.first }
    func shotShown(_ id: String) -> (at: CGPoint, age: Double)? { all.values.lazy.compactMap { $0.shotShown(id) }.first }
    func removeShot(_ id: String) { all.values.forEach { $0.removeShot(id) } }
    func removeCrosshair(_ id: String) { moved[id] = nil; all.values.forEach { $0.removeCrosshair(id) } }
}

/// One screen's marks, target and each gun's crosshair.
@MainActor final class Overlay {
    /// `drawn` is what's in the panel, and `shown` is what should be seen now.
    private var markSize = 1.0, drawnSize = 1.0
    private var panel: OverlayPanel?, drawn = ScreenMarks.none, shown = ScreenMarks.none, number = 0
    private var crosshairs: OverlayPanel?
    private struct Mark { let layer: CALayer, design: Crosshair, colour: CGColor, size: Double }
    private var marks: [String: Mark] = [:]
    /// Where each gun's last shot landed, while that's shown.
    private var shots: [String: (layer: CALayer, time: Double)] = [:]
    private var screen: NSScreen?
    private var target: OverlayPanel?, targetText = ""

    /// `number` tells the marks on one screen from those on the next.
    func use(_ s: NSScreen?, number n: Int) {
        guard s?.displayID != screen?.displayID || s?.frame != panel?.frame || n != number else { return }
        panel?.orderOut(nil); crosshairs?.orderOut(nil); panel = nil; crosshairs = nil; marks = [:]; shots = [:]; screen = s; number = n
        let text = targetText; showTarget(nil); if !text.isEmpty { showTarget(text) }
        let m = shown; shown = .none; show(m, size: markSize)
    }

    func show(_ m: ScreenMarks, size: Double = 1) {
        guard let screen, m != shown || size != markSize else { return }
        let wasVisible = shown != .none
        shown = m; markSize = size
        let on = m != .none
        if on, panel == nil || m != drawn || drawnSize != size {
            let p = panel ?? OverlayPanel(screen: screen)
            if panel == nil { p.alphaValue = 0 }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if let layer = p.contentView?.layer {
                layer.sublayers = nil
                Self.add(m, number: number, to: layer, size: screen.frame.size,
                         scale: screen.backingScaleFactor, markSize: size)
            }
            CATransaction.commit()
            panel = p; drawn = m; drawnSize = size
        }
        // Dragging the slider changes geometry only. Never queue a fade
        // or reorder the overlay for every tick of a live resize.
        guard let panel, on != wasVisible else { return }
        if on { panel.orderFrontRegardless() }
        NSAnimationContext.runAnimationGroup({ $0.duration = on ? 0.05 : 0.4; panel.animator().alphaValue = on ? 1 : 0 }) { [weak self] in
            MainActor.assumeIsolated { if let self, self.shown == .none { panel.orderOut(nil) } }
        }
    }

    /// A target in the middle of the screen with a line of text under it, for lining up the sights. Nil takes it away.
    func showTarget(_ text: String?) {
        guard let text, let screen else { target?.orderOut(nil); target = nil; targetText = ""; return }
        guard text != targetText || target == nil else { return }
        targetText = text
        let p = target ?? OverlayPanel(screen: screen); target = p
        p.contentView?.layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
        if let l = p.contentView?.layer { Self.addTarget(to: l, size: screen.frame.size, text: text, scale: screen.backingScaleFactor) }
        p.orderFrontRegardless()
    }
    private static func addTarget(to layer: CALayer, size: CGSize, text: String, scale: CGFloat) {
        let u = size.height / 1080, c = CGPoint(x: size.width / 2, y: size.height / 2)
        func disc(_ r: CGFloat, _ colour: NSColor) {
            let l = CALayer(); l.frame = CGRect(x: c.x - r * u, y: c.y - r * u, width: 2 * r * u, height: 2 * r * u); l.cornerRadius = r * u; l.backgroundColor = colour.cgColor; layer.addSublayer(l)
        }
        disc(74, .black); disc(66, .white); disc(44, .black); disc(24, .white); disc(8, .systemRed)
        let font = NSFont.systemFont(ofSize: 30 * u, weight: .semibold), s = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.white])
        let w = ceil(s.size().width) + 48 * u, h = ceil(s.size().height) + 24 * u, box = CALayer(), label = CATextLayer()
        box.frame = CGRect(x: c.x - w / 2, y: c.y - 110 * u - h, width: w, height: h); box.cornerRadius = 14 * u; box.backgroundColor = NSColor.black.withAlphaComponent(0.85).cgColor
        label.string = s; label.contentsScale = scale; label.alignmentMode = .center; label.frame = CGRect(x: 0, y: 12 * u, width: w, height: h - 24 * u)
        box.addSublayer(label); layer.addSublayer(box)
    }

    /// Whole pixels, so the edges are sharp.
    private static func add(_ m: ScreenMarks, number: Int, to layer: CALayer, size: CGSize, scale: CGFloat, markSize: Double = 1) {
        for b in m.blocks(width: Int(size.width * scale), height: Int(size.height * scale), number: number, scale: markSize) {
            let l = CALayer(); l.backgroundColor = b.white ? .white : .black
            l.frame = CGRect(x: Double(b.x) / scale, y: size.height - Double(b.y + b.height) / scale, width: Double(b.width) / scale, height: Double(b.height) / scale)
            layer.addSublayer(l)
        }
    }
    private static func position(_ p: (x: Double, y: Double), in size: CGSize) -> CGPoint { CGPoint(x: p.x * size.width, y: (1 - p.y) * size.height) }

    /// The marks, crosshairs and shots as a picture, half on white and half on black, for checking without covering anyone's screen. A shot's last number is its age.
    static func drawing(size: CGSize, _ m: ScreenMarks, number: Int = 0, markSize: Double = 1, crosshairs: [((x: Double, y: Double), Crosshair, NSColor)] = [], shots: [((x: Double, y: Double), NSColor, Double)] = [], target: String? = nil) -> NSBitmapImageRep? {
        let root = CALayer(); root.frame = CGRect(origin: .zero, size: size); root.backgroundColor = .black
        if target == nil { let page = CALayer(); page.backgroundColor = .white; page.frame = CGRect(x: 0, y: 0, width: size.width / 2, height: size.height); root.addSublayer(page) }
        add(m, number: number, to: root, size: size, scale: 1, markSize: markSize)
        for (at, colour, age) in shots { let d = dot(colour.cgColor, scale: 1); d.position = position(at, in: size); d.opacity = Float(shotStrength(age)); root.addSublayer(d) }
        for (at, design, colour) in crosshairs { if let m = mark(design, colour.cgColor, scale: 1) { m.position = position(at, in: size); root.addSublayer(m) } }
        if let target { addTarget(to: root, size: size, text: target, scale: 1) }
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let c = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        root.layoutIfNeeded(); root.render(in: c.cgContext); return rep
    }

    /// `at` is 0 to 1 across the screen from the top left. Nil hides the crosshair.
    func crosshair(_ id: String, at p: (x: Double, y: Double)?, design: Crosshair, colour: NSColor, size: Double = 1, hidden: Bool = false) {
        guard let screen else { return }
        let shade = Self.shade(colour)
        CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
        if let m = marks[id], m.design != design || m.colour != shade || m.size != size { m.layer.removeFromSuperlayer(); marks[id] = nil }
        guard let p, (0...1).contains(p.x), (0...1).contains(p.y) else { marks[id]?.layer.isHidden = true; return }
        guard let layer = marks[id]?.layer ?? Self.mark(design, shade, scale: screen.backingScaleFactor) else { return removeCrosshair(id) }
        if marks[id] == nil {
            layer.setAffineTransform(CGAffineTransform(scaleX: size, y: size))
            front(on: screen, hidden: hidden)?.addSublayer(layer)
            marks[id] = Mark(layer: layer, design: design, colour: shade, size: size)
        }
        layer.isHidden = false; layer.position = Self.position(p, in: screen.frame.size)
    }
    func shown(_ id: String) -> (design: Crosshair, colour: CGColor, at: CGPoint)? { marks[id].flatMap { $0.layer.isHidden ? nil : ($0.design, $0.colour, $0.layer.position) } }
    func hideCrosshair(_ id: String) { CATransaction.begin(); CATransaction.setDisableActions(true); marks[id]?.layer.isHidden = true; CATransaction.commit() }
    func removeCrosshair(_ id: String) { marks.removeValue(forKey: id)?.layer.removeFromSuperlayer(); closeIfEmpty() }
    /// The same shade as in the window, which differs a little between light and dark.
    private static func shade(_ colour: NSColor) -> CGColor { var s = colour.cgColor; NSApp.effectiveAppearance.performAsCurrentDrawingAppearance { s = colour.cgColor }; return s }
    /// What the crosshairs and the shots are drawn on.
    private func front(on screen: NSScreen, hidden: Bool) -> CALayer? {
        if crosshairs == nil { crosshairs = OverlayPanel(screen: screen); if !hidden { crosshairs?.orderFrontRegardless() } }
        return crosshairs?.contentView?.layer
    }
    private func closeIfEmpty() { if marks.isEmpty, shots.isEmpty { crosshairs?.orderOut(nil); crosshairs = nil } }

    /// Marks where a gun's shot landed. It fades by itself, or gives way to that gun's next one.
    func shot(_ id: String, at p: (x: Double, y: Double), colour: NSColor, hidden: Bool = false) {
        guard let screen, let front = front(on: screen, hidden: hidden) else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
        shots[id]?.layer.removeFromSuperlayer()
        let l = Self.dot(Self.shade(colour), scale: screen.backingScaleFactor); l.position = Self.position(p, in: screen.frame.size); front.insertSublayer(l, at: 0)
        // Its own strength is nothing, so it can't be left behind, even if the app is too busy to take it away.
        let fade = CAKeyframeAnimation(keyPath: "opacity"); fade.values = [1, 1, 0]; fade.keyTimes = [0, NSNumber(value: Self.shotHolds / Self.shotLasts), 1]; fade.duration = Self.shotLasts
        l.opacity = 0; l.add(fade, forKey: nil); shots[id] = (l, hostTime())
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.shotLasts) { [weak self, weak l] in if let self, let l, shots[id]?.layer === l { removeShot(id) } }
    }
    func removeShot(_ id: String) { guard let s = shots.removeValue(forKey: id) else { return }; s.layer.removeFromSuperlayer(); closeIfEmpty() }
    func shotShown(_ id: String) -> (at: CGPoint, age: Double)? { shots[id].map { ($0.layer.position, hostTime() - $0.time) } }
    /// How long a shot stays at full strength, and how long until it's gone, in seconds.
    static let shotHolds = 0.25, shotLasts = 0.6
    static func shotStrength(_ age: Double) -> Double { age < 0 || age >= shotLasts ? 0 : age <= shotHolds ? 1 : 1 - (age - shotHolds) / (shotLasts - shotHolds) }

    /// A dot in the gun's colour in a white ring with a soft dark edge, so it shows on any background and isn't taken for a crosshair.
    private static func dot(_ colour: CGColor, scale: CGFloat) -> CALayer {
        let holder = CALayer(), r = 12.0; holder.bounds = CGRect(x: 0, y: 0, width: 2 * r, height: 2 * r)
        for (size, c) in [(r, NSColor.black.withAlphaComponent(0.55).cgColor), (r - 1.5, .white), (r - 5, colour)] {
            let l = CALayer(); l.frame = CGRect(x: r - size, y: r - size, width: 2 * size, height: 2 * size); l.cornerRadius = size; l.backgroundColor = c; l.contentsScale = scale; holder.addSublayer(l)
        }
        return holder
    }

    /// The design in its colour, with a soft dark edge so it shows on any background. Nil for none.
    private static func mark(_ design: Crosshair, _ colour: CGColor, scale: CGFloat) -> CALayer? {
        guard let d = design.drawing else { return nil }
        let size = Crosshair.size, holder = CALayer(); holder.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        var up = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size)      // y goes up here
        let lines = d.lines.copy(using: &up), shapes = d.shapes.copy(using: &up), edge = NSColor.black.withAlphaComponent(0.55).cgColor
        func add(_ path: CGPath?, fill: CGColor?, stroke: CGColor?, width: Double) {
            let l = CAShapeLayer(); l.path = path; l.fillColor = fill; l.strokeColor = stroke; l.lineWidth = width; l.lineCap = .round; l.lineJoin = .round; l.contentsScale = scale; holder.addSublayer(l)
        }
        // The edge is one shape, or it would be darker where lines and dots overlap.
        let all = CGMutablePath(); if let l = lines?.copy(strokingWithWidth: d.width + 3, lineCap: .round, lineJoin: .round, miterLimit: 10) { all.addPath(l) }
        if let shapes, !shapes.isEmpty { all.addPath(shapes.union(shapes.copy(strokingWithWidth: 3, lineCap: .round, lineJoin: .round, miterLimit: 10))) }
        add(all.normalized(), fill: edge, stroke: nil, width: 0)
        add(lines, fill: nil, stroke: colour, width: d.width); add(shapes, fill: colour, stroke: nil, width: 0)
        return holder
    }
}

/// A small live picture in the corner of a screen for each gun that takes pictures.
@MainActor final class Viewfinders {
    private var panels: [USBLocation: (panel: OverlayPanel, gun: ObjectIdentifier)] = [:]
    /// Keeps them off the screen, for checks.
    var isHidden = false

    /// `clearOfMarks`: other guns are aiming, so keep off the edge, where their marks go.
    func show(_ guns: [GunSession], on screen: NSScreen?, clearOfMarks: Bool) {
        for (id, p) in panels where isHidden || screen == nil || !guns.contains(where: { $0.id == id && ObjectIdentifier($0) == p.gun }) { p.panel.orderOut(nil); panels[id] = nil }
        guard !isHidden, let screen else { return }
        for (g, frame) in zip(guns, Self.places(guns.count, in: screen.visibleFrame, of: screen.frame, clearOfMarks: clearOfMarks)) {
            if panels[g.id] == nil {
                let p = OverlayPanel(frame: frame), v = NSHostingView(rootView: Viewfinder(gun: g)); v.sizingOptions = []; p.contentView = v; panels[g.id] = (p, ObjectIdentifier(g))
            }
            panels[g.id]?.panel.setFrame(frame, display: true); panels[g.id]?.panel.orderFrontRegardless()
        }
    }
    /// Side by side in the bottom right corner, above the Dock.
    static func places(_ n: Int, in free: NSRect, of all: NSRect, clearOfMarks: Bool) -> [NSRect] {
        guard n > 0 else { return [] }
        let edge = clearOfMarks ? (all.width * 0.055).rounded() : 24, gap = 16.0, right = min(free.maxX - 24, all.maxX - edge), bottom = max(free.minY + 24, all.minY + edge)
        let room = (right - free.minX - 24 + gap) / Double(n) - gap, w = min(min(max(all.width / 4, 320), 640), room).rounded(), h = (w * 3 / 4).rounded()
        return (0..<n).map { NSRect(x: right - Double(n - $0) * (w + gap) + gap, y: bottom, width: w, height: h) }
    }
}

/// What a gun that takes pictures sees now, or for a moment the picture it just took.
struct Viewfinder: View {
    let gun: GunSession
    @Environment(\.accessibilityReduceMotion) private var calm
    var body: some View {
        GeometryReader { g in
            let u = g.size.width / 480, calm = calm
            ZStack {
                Color.black
                if let p = gun.still ?? gun.picture { Image(decorative: p, scale: 1).resizable() }
                else { Text(gun.status).font(.system(size: 17 * u, weight: .medium)).foregroundStyle(.white).multilineTextAlignment(.center).padding(24 * u) }
            }
            .keyframeAnimator(initialValue: 0.0, trigger: gun.photos) { v, flash in v.overlay(Color.white.opacity(calm ? 0 : flash)) } keyframes: { _ in
                KeyframeTrack { MoveKeyframe(0.9); LinearKeyframe(0, duration: 0.25) }
            }
            .overlay(alignment: .bottomLeading) {
                Text(gun.photoNote ?? gun.settings.name).font(.system(size: 15 * u, weight: .semibold)).foregroundStyle(.white).lineLimit(2)
                    .padding(.horizontal, 12 * u).padding(.vertical, 6 * u).background(.black.opacity(0.65), in: .rect(cornerRadius: 9 * u)).padding(12 * u)
            }
            .clipShape(.rect(cornerRadius: 16 * u))
            .overlay { RoundedRectangle(cornerRadius: 16 * u).strokeBorder(Color(nsColor: gun.colour), lineWidth: 3 * u) }
        }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0 }
    /// Stays the same when the display is unplugged and plugged back in.
    var permanentID: String { CGDisplayCreateUUIDFromDisplayID(displayID).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? "" }
}

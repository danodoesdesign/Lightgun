import LightgunCore
import MetalKit
import Observation
import SwiftUI

/// Only presentation state. A preview never calls a gun, posts a key or
/// moves the pointer. Each displayed gun has its own set of controls.
@MainActor @Observable public final class ModelControls {
    public var playing = true
    public private(set) var preview: GunButton?
    public fileprivate(set) var hovered: GunButton?
    public private(set) var unavailable = false
    fileprivate var side: Bool
    @ObservationIgnored fileprivate var showingRight = false
    fileprivate var revision = 0
    @ObservationIgnored private var endPreview: Task<Void, Never>?

    public let elevation: Float

    public init(facingRight: Bool = false, elevation: Float = 0) {
        side = facingRight
        showingRight = facingRight
        self.elevation = elevation
    }

    public func flip() { face(right: !showingRight) }

    public func face(right: Bool) {
        side = right
        revision &+= 1
        playing = false
    }

    public func tryButton(_ button: GunButton) {
        let right = button == .rearRight || button == .frontRight
        if showingRight != right, button != .pump, button != .trigger { face(right: right) }
        hold(button)
        endPreview = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(550))
            guard !Task.isCancelled else { return }
            self?.hold(nil)
        }
    }

    fileprivate func hold(_ button: GunButton?) {
        endPreview?.cancel()
        endPreview = nil
        preview = button
    }

    fileprivate func failed() { unavailable = true }
}

public struct GunModelView: NSViewRepresentable {
    public let inputs: GunInputs
    public let colour: Int
    public let controls: ModelControls
    public let active: Bool
    public let select: (() -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme

    public init(inputs: GunInputs, colour: Int, controls: ModelControls,
                active: Bool = true, select: (() -> Void)? = nil) {
        self.active = active
        self.select = select
        self.inputs = inputs
        self.colour = colour
        self.controls = controls
    }

    public func makeNSView(context: Context) -> MTKView {
        ModelCanvas(controls)
    }

    public func updateNSView(_ view: MTKView, context: Context) {
        guard let canvas = view as? ModelCanvas else { return }
        canvas.select = select
        canvas.update(
            active ? inputs : GunInputs(), colour: colour, active: active, preview: active ? controls.preview : nil, playing: active && controls.playing,
            revision: controls.revision, reduced: reduced, dark: scheme == .dark)
    }

    public static func dismantleNSView(_ view: MTKView, coordinator: ()) {
        (view as? ModelCanvas)?.detach()
    }
}

@MainActor final class ModelCanvas: MTKView {
    private let controls: ModelControls
    private(set) var motion: ModelMotion
    private var inputs = GunInputs()
    private var revision: Int
    private var colour = 0
    var select: (() -> Void)?
    private var active = true
    private var resume: Task<Void, Never>?
    private var pickedAtDown = false
    private var dark = false
    private var renderer: ModelRenderer?
    private var loader: Task<Void, Never>?
    private var link: CADisplayLink?
    var isAnimating: Bool { link?.isPaused == false }
    private(set) var hasDrawn = false
    private var last: CFTimeInterval?
    private var tracking: NSTrackingArea?
    private var contact: CGPoint?
    private var dragging = false
    private var configured = false
    private var previousPreview: GunButton?
    private var isVisibleOnScreen: Bool {
        window?.occlusionState.contains(.visible) == true && !isHiddenOrHasHiddenAncestor && !visibleRect.isEmpty
    }
    private static let idleRate = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)

    init(_ controls: ModelControls) {
        self.controls = controls
        motion = ModelMotion(facingRight: controls.side)
        revision = controls.revision
        super.init(frame: .zero, device: nil)
        isPaused = true
        enableSetNeedsDisplay = false
        autoResizeDrawable = true
        colorPixelFormat = ModelRenderer.format
        depthStencilPixelFormat = ModelRenderer.depth
        colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        clearColor = MTLClearColorMake(0, 0, 0, 0)
        layer?.isOpaque = false
        loader = Task { [weak self] in
            let shared = await Task.detached(priority: .userInitiated) { ModelRenderer.shared }.value
            guard let self, !Task.isCancelled else { return }
            guard let shared else { controls.failed(); return }
            self.renderer = shared
            self.device = shared.gpu
            self.sampleCount = shared.samples
            self.wake()
        }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("Not used from a nib") }

    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func update(_ inputs: GunInputs, colour: Int, active: Bool, preview: GunButton?, playing: Bool,
                revision: Int, reduced: Bool, dark: Bool) {
        // Unrelated changes such as reading quality and camera rate
        // must not schedule another frame for a paused or held model.
        if configured, active == self.active, inputs == self.inputs, colour == self.colour,
           dark == self.dark, motion.reduced == reduced,
           revision == self.revision, motion.playing == playing,
           preview == previousPreview { return }
        if !active {
            resume?.cancel()
            motion.hovering = false
        }
        self.active = active
        previousPreview = preview
        self.colour = colour
        self.dark = dark
        self.inputs = inputs
        motion.reduced = reduced
        if revision != self.revision {
            self.revision = revision
            motion.turn(to: controls.side ? ModelPose.reverse : ModelPose.home, play: playing)
            if !playing && contact == nil { resumeLater() }
        } else if motion.playing != playing {
            motion.play(playing)
        }
        motion.report(inputs, preview: preview, visible: active && configured && isVisibleOnScreen)
        configured = true
        wake()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopLink()
        guard let window else { return }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(visibilityChanged), name: NSWindow.didChangeOcclusionStateNotification, object: window)
        center.addObserver(self, selector: #selector(resignedKey), name: NSWindow.didResignKeyNotification, object: window)
        center.addObserver(self, selector: #selector(suspend), name: NSWindow.willCloseNotification, object: window)
        let clock = displayLink(target: self, selector: #selector(tick))
        clock.isPaused = true
        clock.add(to: .main, forMode: .common)
        link = clock
        wake()
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
        last = nil
        let center = NotificationCenter.default
        for notification in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didResignKeyNotification, NSWindow.willCloseNotification] {
            center.removeObserver(self, name: notification, object: nil)
        }
    }

    func detach() {
        resume?.cancel()
        loader?.cancel()
        select = nil
        stopLink()
        releaseDrawables()
    }

    override func viewDidHide() { super.viewDidHide(); suspend() }
    override func viewDidUnhide() { super.viewDidUnhide(); wake() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); wake() }
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); wake() }
    @objc private func visibilityChanged() {
        if isVisibleOnScreen { wake() } else { suspend() }
    }

    @objc private func suspend() {
        last = nil
        link?.isPaused = true
        stopTrackingPress()
        motion.hovering = false
        setHover(nil)
        motion.report(inputs, preview: nil, visible: false)
        releaseDrawables()
    }

    private func wake() {
        guard isVisibleOnScreen, renderer != nil else { return }
        link?.isPaused = false
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard isVisibleOnScreen else { return suspend() }
        let next = link.targetTimestamp
        let moving = motion.step(next - (last ?? link.timestamp))
        let rate: CAFrameRateRange = motion.playing && inputs.held.isEmpty && controls.preview == nil && !dragging
            ? Self.idleRate : .default
        if link.preferredFrameRateRange != rate { link.preferredFrameRateRange = rate }
        controls.showingRight = motion.pose.orientation.act(ModelPose.z).z < 0
        draw()
        last = moving ? next : nil
        link.isPaused = !moving
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let renderer, let pass = currentRenderPassDescriptor, let drawable = currentDrawable,
              let commands = renderer.queue.makeCommandBuffer() else { return }
        guard renderer.encode(pose: motion.pose.raised(by: controls.elevation), colour: colour, dark: dark, active: active, size: bounds.size,
                              pass: pass, commands: commands) else { return }
        commands.present(drawable)
        commands.commit()
        hasDrawn = true
    }

    // MARK: Direct manipulation

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func resetCursorRects() {
        let cursor: NSCursor
        if !active { cursor = select == nil ? .arrow : .pointingHand }
        else if dragging { cursor = .closedHand }
        else { cursor = controls.hovered == nil ? .openHand : .pointingHand }
        addCursorRect(bounds, cursor: cursor)
    }

    private func pick(_ point: CGPoint) -> GunButton? {
        let pose = motion.pose.raised(by: controls.elevation)
        return renderer?.mesh.hit(at: point, camera: ModelCamera(pose: pose, size: bounds.size), pose: pose)
    }

    private func setHover(_ button: GunButton?) {
        guard controls.hovered != button else { return }
        controls.hovered = button
        window?.invalidateCursorRects(for: self)
    }

    override func mouseMoved(with event: NSEvent) {
        guard active, !dragging, contact == nil else { return }
        let hit = pick(convert(event.locationInWindow, from: nil))
        if motion.hovering != (hit != nil) {
            motion.hovering = hit != nil
            wake()
        }
        setHover(hit)
    }

    override func mouseEntered(with event: NSEvent) {
        mouseMoved(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        motion.hovering = false
        setHover(nil)
        wake()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let at = convert(event.locationInWindow, from: nil)
        resume?.cancel()
        contact = at
        pickedAtDown = false
        guard active else { return }
        if event.clickCount == 2 {
            pickedAtDown = true
            controls.face(right: false)
            return
        }
        if let hit = pick(at) {
            pickedAtDown = true
            controls.hold(hit)
            motion.report(inputs, preview: hit, visible: true)
            wake()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let contact else { return }
        let p = convert(event.locationInWindow, from: nil)
        let dx = p.x - contact.x, dy = p.y - contact.y
        guard dragging || hypot(dx, dy) > 3 else { return }
        if !dragging {
            dragging = true
            guard active else { return }
            motion.hovering = false
            setHover(nil)
            controls.hold(nil)
            motion.report(inputs, preview: nil, visible: true)
            controls.playing = false
            window?.invalidateCursorRects(for: self)
        }
        guard active else { return }
        motion.drag(dx: Float(dx), dy: Float(dy), diameter: Float(min(bounds.width, bounds.height)))
        self.contact = p
        wake()
    }

    override func mouseUp(with event: NSEvent) {
        let open = contact != nil && !dragging && !pickedAtDown && bounds.contains(convert(event.locationInWindow, from: nil))
        stopTrackingPress()
        if active && !controls.playing { resumeLater() }
        if open { select?() }
        wake()
    }

    /// Let the person inspect the angle they chose, then return to the
    /// turntable without needing a row of playback buttons.
    private func resumeLater() {
        resume?.cancel()
        guard !motion.reduced, active else { return }
        resume = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard let self, self.contact == nil, self.active else { return }
            self.controls.playing = true
        }
    }

    /// Tracking areas are active only while the window is key. Switching
    /// apps over a control can otherwise leave a stale hover or press.
    @objc private func resignedKey() {
        stopTrackingPress()
        motion.hovering = false
        setHover(nil)
        wake()
    }

    private func stopTrackingPress() {
        guard contact != nil else { return }
        contact = nil
        dragging = false
        controls.hold(nil)
        motion.report(inputs, preview: nil, visible: true)
        window?.invalidateCursorRects(for: self)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36, let select { select(); return }
        guard active else { return super.keyDown(with: event) }
        let delta: (Float, Float)
        switch event.keyCode {
        case 123: delta = (-1, 0)
        case 124: delta = (1, 0)
        case 125: delta = (0, -1)
        case 126: delta = (0, 1)
        case 49 where !motion.reduced: resume?.cancel(); controls.playing.toggle(); return
        case 53: controls.face(right: false); return
        default: return super.keyDown(with: event)
        }
        controls.playing = false
        setHover(nil)
        motion.hovering = false
        motion.drag(dx: delta.0, dy: delta.1, diameter: 12)
        resumeLater()
        wake()
    }
}

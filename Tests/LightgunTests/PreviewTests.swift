import AppKit
import BarKit
import simd
import LightgunCore
import SwiftUI
import Testing
@testable import Lightgun
@testable import LightgunModel

/// Exports real SwiftUI views and Metal poses. It doesn't screen-record,
/// open a physical gun, or send mouse events to another application.
@MainActor struct PreviewTests {
    private enum Scene: String, CaseIterable {
        case inputs, pair, sights, controls, choices, menu, menuControls, menuSettings, idle, menuSolo, menuIdle
        var isMenu: Bool { [.menu, .menuControls, .menuSettings, .menuSolo, .menuIdle].contains(self) }
        var size: CGSize {
            switch self {
            // Refit to the menu's intrinsic height after populating the host.
            case .menu, .menuControls, .menuSettings, .menuSolo, .menuIdle:
                CGSize(width: MenuTheme.Metrics.width, height: 480)
            case .inputs, .pair, .idle: CGSize(width: 1040, height: 604)
            case .controls: CGSize(width: 1040, height: 778)
            case .sights, .choices: CGSize(width: 1040, height: 674)
            }
        }
        var dark: Bool { [.inputs, .controls, .choices, .menu, .menuSettings, .menuIdle].contains(self) }
        var frames: Int {
            switch self {
            case .inputs, .menu: 100
            case .pair: 315
            case .sights: 150
            default: 1
            }
        }

        /// One turn in half the live duration, with the viewer's easing.
        func pose(_ i: Int, _ frame: Int, _ motion: ModelMotion) -> ModelPose {
            var p = motion.pose
            let a = 2 * Float.pi * Float(frame) / Float(frames)
            if self == .pair {
                let phase = a + (i == 0 ? Float.pi : 0)
                p.orientation = ModelPose.display(yaw: phase + 0.51 * cos(phase) - 0.21 * sin(2 * phase))
                p.lift = 0.012 * sin(phase * 4)
            } else if self == .inputs || self == .menu {
                let angle = 0.43 + 0.20 * sin(a)
                p.orientation = ModelPose.display(yaw: i == 0 ? .pi - angle : angle)
                p.lift = 0.01 * sin(2 * a)
            } else {
                // The live viewer has a 21-second cycle. The shorter crosshair
                // loop must finish its own vertical motion at the cut.
                if self == .sights { p.lift = 0.008 * sin(2 * a) }
                let angle = 0.42 + (self == .sights ? 0.16 * sin(a) : 0)
                p.orientation = ModelPose.display(yaw: i == 0 ? .pi - angle : angle)
            }
            return p
        }
    }

    @Test func previewLoopsReturnToStartingPose() {
        for scene in Scene.allCases where scene.frames > 1 {
            for gun in 0..<2 {
                var motion = ModelMotion(facingRight: gun == 0)
                let first = scene.pose(gun, 0, motion)
                for _ in 0..<scene.frames {
                    _ = motion.step(scene == .pair ? 1.0 / 30 : 1.0 / 25)
                }
                let next = scene.pose(gun, scene.frames, motion)
                #expect(abs(first.lift - next.lift) < 0.00001)
                #expect(abs(simd_dot(first.orientation.vector, next.orientation.vector)) > 0.99999)
            }
        }
    }

    private final class PreviewWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["LIGHTGUN_PREVIEWS"] != nil))
    func renderPreviews() async throws {
        let env = ProcessInfo.processInfo.environment
        let folder = URL(fileURLWithPath: try #require(env["LIGHTGUN_PREVIEWS"]), isDirectory: true)
        _ = NSApplication.shared
        let model = AppModel(simulated: true)
        model.overlay.hidesCrosshairs = true
        model.viewfinders.isHidden = true
        model.settings.marks = .none
        do {
            try await render(model, into: folder, stills: env["LIGHTGUN_STILLS_ONLY"] != nil)
        } catch {
            await model.shutDown()
            throw error
        }
        await model.shutDown()
    }

    private func render(_ model: AppModel, into folder: URL, stills: Bool) async throws {
        try #require(ModelRenderer.shared != nil)
        let end = hostTime() + 12
        while (!model.canPlayDemo || !model.guns.allSatisfy({ $0.reading.trusted })) && hostTime() < end {
            try await Task.sleep(for: .milliseconds(40))
        }
        try #require(model.guns.count == 2 && model.canPlayDemo)
        let left = model.guns[0], right = model.guns[1]
        for (i, gun) in model.guns.enumerated() {
            gun.settings.colour = 1 - i
            gun.settings.mode = .pointerOnClick
            gun.settings.pointerOnClick[.trigger].action = .click(i == 0 ? .left : .right)
        }
        try await Task.sleep(for: .seconds(1.6))
        let requested = ProcessInfo.processInfo.environment["LIGHTGUN_SCENES"]?.split(separator: ",")
        for scene in Scene.allCases where requested?.contains(Substring(scene.rawValue)) ?? true {
            let out = folder.appendingPathComponent(scene.rawValue, isDirectory: true)
            try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
            let size = scene.size
            let rect = CGRect(origin: CGPoint(x: -20000, y: -20000), size: size)
            let win = PreviewWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
            win.appearance = NSAppearance(named: scene.dark ? .darkAqua : .aqua)
            // Match BarKit's other README menus at a known contrast in Dark Mode.
            let canvas = scene.isMenu && scene.dark
                ? NSColor(srgbRed: 0.176, green: 0.176, blue: 0.184, alpha: 1)
                : .windowBackgroundColor
            let host = NSHostingView(rootView: AnyView(EmptyView()))
            win.contentView = host
            defer { win.contentView = nil }
            // Seed each scene from held switches, ignoring taps in an earlier clip.
            var views = [ModelMotion(facingRight: true), ModelMotion()]
            if (scene == .idle || scene == .menuSolo), model.guns.contains(where: { $0 === left }) {
                model.disconnectPretend(left)
            }
            if scene == .menuIdle {
                for gun in model.guns { model.disconnectPretend(gun) }
            }
            for f in 0..<(stills ? 1 : scene.frames) {
                if scene == .inputs || scene == .menu {
                    // Raw reports follow the same path as a physical button press.
                    switch f {
                    case 10: model.holdPretend(0, 1)
                    case 24: model.holdPretend(0, 0)
                    case 29: model.holdPretend(1, 0, 1)
                    case 43: model.holdPretend(1, 0)
                    case 48: model.holdPretend(0, 2)
                    case 57: model.holdPretend(1, scene == .menu ? 1 : 4)
                    case 70: model.holdPretend(0, 0)
                    case 73: model.holdPretend(1, 0)
                    case 78: model.holdPretend(0, 1); model.holdPretend(1, 1)
                    case 90: model.holdPretend(0, 0); model.holdPretend(1, 0)
                    default: break
                    }
                    if [10, 24, 29, 43, 48, 57, 70, 73, 78, 90].contains(f) {
                        try await Task.sleep(for: .milliseconds(75))
                    }
                } else if scene == .controls {
                    model.holdPretend(0, 35)
                    model.holdPretend(1, 4, 1)
                    try await Task.sleep(for: .milliseconds(130))
                } else if scene == .sights {
                    let designs: [Crosshair] = [.classic, .scope, .brackets, .dot, .classic]
                    let design = designs[min(f / 30, 4)]
                    if left.crosshair != design { left.crosshair = design }
                    let shrink = min(1.0, max(0, min(Double(f - 34), Double(90 - f)) / 21))
                    let scale = 1 - (12 * shrink).rounded() * 0.05
                    if left.settings.crosshairScale != scale { left.settings.crosshairScale = scale }
                }
                var poses = [Int: ModelPose]()
                for (i, gun) in [left, right].enumerated() {
                    views[i].report(gun.inputs, preview: nil, visible: f > 0 && scene.frames > 1)
                    _ = views[i].step(scene == .pair ? 1.0 / 30 : 1.0 / 25)
                    poses[gun.settings.colour] = scene.pose(i, f, views[i])
                }
                let body: AnyView
                switch scene {
                case .menu, .menuControls, .menuSettings, .menuSolo, .menuIdle:
                    body = AnyView(LightgunMenu(model: model, controlsExpanded: scene == .menuControls,
                                               settingsExpanded: scene == .menuSettings))
                case .inputs, .pair, .idle: body = AnyView(SettingsView(model: model))
                case .sights, .choices:
                    let gun = scene == .choices ? right : left
                    body = AnyView(SettingsView(model: model, selection: gun.id, tab: .crosshair))
                case .controls: body = AnyView(SettingsView(model: model, selection: left.id, tab: .buttons))
                }
                host.rootView = AnyView(body
                    .environment(\.modelStills, true).environment(\.stillPoses, poses)
                    .environment(\.colorScheme, scene.dark ? .dark : .light)
                    .environment(\.appearsActive, true)
                    .tint(.accentColor)
                    .transaction { $0.disablesAnimations = true }
                    .frame(width: size.width, height: scene.isMenu ? nil : size.height)
                    .background(Color(nsColor: canvas)))
                if scene.isMenu {
                    let height = host.fittingSize.height.rounded(.up)
                    try #require(height > 0 && height < 1100)
                    win.setContentSize(CGSize(width: size.width, height: height))
                } else { host.frame.size = size }
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(f == 0 ? 450 : 10))
                try autoreleasepool {
                    host.layoutSubtreeIfNeeded()
                    let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: rep)
                    let image = try #require(rep.representation(using: .png, properties: [:]))
                    try image.write(to: out.appendingPathComponent(String(format: "%04d.png", f)))
                }
            }
            if scene == .controls || scene == .inputs || scene == .menu {
                model.holdPretend(0, 0)
                model.holdPretend(1, 0)
                try await Task.sleep(for: .milliseconds(100))
            }
            print("Rendered \(scene.rawValue)")
        }
    }
}

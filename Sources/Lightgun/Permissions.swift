import LightgunCore
import AVFoundation
import CoreGraphics

/// The permissions macOS asks about. Each is requested only when the person presses its button.
enum Permission: CaseIterable, Identifiable {
    case camera, screen, shortcuts
    var id: Self { self }
    var key: String { switch self { case .camera: "camera"; case .screen: "screen"; case .shortcuts: "shortcuts" } }
    var title: String {
        switch self { case .camera: "Camera"; case .screen: "Screen & System Audio Recording"; case .shortcuts: "Clicking and shortcuts" }
    }
    var reason: String {
        switch self {
        case .camera: "Lets the app see through the gun’s camera."
        case .screen: "Lets the app compare what’s on your screen with what the gun sees. It stays on this Mac, and is only saved when you record a test."
        case .shortcuts: "Needed for Pointer on click mode, and for shortcuts with two or more modifier keys, like ⇧⌘S. macOS treats this as its strictest permission."
        }
    }
    var isGranted: Bool {
        switch self {
        case .camera: AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        case .screen: CGPreflightScreenCaptureAccess()
        case .shortcuts: CGPreflightPostEventAccess()
        }
    }
    /// Runs this same app with `--permissions`, which prints what it's allowed and exits. Nil if that didn't work.
    static func askAfresh() async -> Set<Permission>? {
        guard let me = Bundle.main.executableURL else { return nil }
        return await withCheckedContinuation { done in
            DispatchQueue.global(qos: .utility).async {
                let p = Process(), out = Pipe(); p.executableURL = me; p.arguments = ["--permissions"]; p.standardOutput = out; p.standardError = FileHandle.nullDevice
                guard (try? p.run()) != nil else { return done.resume(returning: nil) }
                let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(whereSeparator: \.isWhitespace); p.waitUntilExit()
                done.resume(returning: said.first == "allowed" ? Set(allCases.filter { said.contains(Substring($0.key)) }) : nil)
            }
        }
    }
    static func printAll() { print((["allowed"] + allCases.filter(\.isGranted).map(\.key)).joined(separator: " ")) }

    var settingsURL: URL {
        let pane = switch self { case .camera: "Privacy_Camera"; case .screen: "Privacy_ScreenCapture"; case .shortcuts: "Privacy_Accessibility" }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!
    }
    /// Shows macOS's own question, or returns false if it has already been answered with no.
    @MainActor func request() async -> Bool {
        switch self {
        case .camera:
            guard AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined else { return isGranted }
            return await AVCaptureDevice.requestAccess(for: .video)
        case .screen: return CGRequestScreenCaptureAccess()
        case .shortcuts: return CGRequestPostEventAccess()
        }
    }
}

/// Presses shortcuts the gun can't type by itself.
enum ShortcutPresser {
    static func press(_ k: KeyStroke, down: Bool) {
        guard CGPreflightPostEventAccess(), let e = CGEvent(keyboardEventSource: CGEventSource(stateID: .privateState), virtualKey: k.keyCode, keyDown: down) else { return }
        var flags: CGEventFlags = []
        if k.modifiers.contains(.control) { flags.insert(.maskControl) }
        if k.modifiers.contains(.option) { flags.insert(.maskAlternate) }
        if k.modifiers.contains(.shift) { flags.insert(.maskShift) }
        if k.modifiers.contains(.command) { flags.insert(.maskCommand) }
        e.flags = flags; e.post(tap: .cghidEventTap)
    }
}

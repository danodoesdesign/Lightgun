// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Lightgun",
    platforms: [.macOS(.v15)],
    targets: [
        // The same BarKit components as Rotary, pinned for offline builds.
        .target(name: "BarKit", path: "Vendor/BarKit/Sources/BarKit",
                swiftSettings: [.swiftLanguageMode(.v6)], linkerSettings: [.linkedFramework("ServiceManagement")]),
        // Keep the speed flags in debug builds too: without them the aiming code can't keep up with 60 frames a second.
        .target(name: "AimCore", cSettings: [.unsafeFlags(["-O3", "-ffast-math"])]),
        .target(name: "SindenGun"),
        .target(name: "CameraControl", linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]),
        // Sampling camera brightness every tenth frame also needs to keep
        // pace with AimCore in debug. Preserve the debug assertions and
        // leave the app, viewer and tests unoptimised for the debugger.
        .target(
            name: "LightgunCore",
            dependencies: ["AimCore", "SindenGun", "CameraControl"],
            swiftSettings: [.unsafeFlags(["-O", "-assert-config", "Debug"], .when(configuration: .debug))]
        ),
        // A pretend gun and camera, for tests and the "Lightgun Preview" build only.
        // Optimised in debug builds too, or drawing its pictures takes minutes in the tests.
        .target(name: "Simulation", dependencies: ["LightgunCore"], swiftSettings: [.unsafeFlags(["-O"])]),
        .target(name: "LightgunModel", dependencies: ["LightgunCore"], resources: [.copy("Resources/Sinden.mesh"), .copy("Resources/SindenOcclusion.png")]),
        .executableTarget(name: "Lightgun", dependencies: ["BarKit", "LightgunCore", "LightgunModel", "Simulation"]),
        .executableTarget(name: "aimreplay", dependencies: ["LightgunCore"]),
        .testTarget(name: "LightgunTests", dependencies: ["BarKit", "LightgunCore", "LightgunModel", "Simulation", "Lightgun"]),
    ],
    swiftLanguageModes: [.v5]
)

# Developing Lightgun

## Source layout

| Folder | Responsibility |
| --- | --- |
| [Lightgun](../Sources/Lightgun) | SwiftUI window, menu, overlays and camera controls |
| [BarKit](../Vendor/BarKit) | Shared device shelf, grid, controls and menu preferences |
| [LightgunModel](../Sources/LightgunModel) | Metal renderer, picking, button travel and 3D assets |
| [LightgunCore](../Sources/LightgunCore) | Per-gun settings, screen capture and input routing |
| [AimCore](../Sources/AimCore) | Camera matching, marker layout and screen tracking in C |
| [SindenGun](../Sources/SindenGun) | USB serial protocol |
| [CameraControl](../Sources/CameraControl) | Camera exposure and gain |
| [Simulation](../Sources/Simulation) | Simulated serial devices and camera frames |
| [aimreplay](../Sources/aimreplay) | Local playback of tracking tests |
| [Tests](../Tests/LightgunTests) and [Checks](../Checks) | Swift tests and native checks with known aim points |

## Source history

The original Lightgun starter kit from December 2026 included the first versions of [AimCore](../Sources/AimCore) and [SindenGun](../Sources/SindenGun), the two C checks and their [simulated pictures](../Checks/pictures). The [third-party notices](../NOTICE) identify the upstream USB protocol, handshake phrases and camera example.

## Menu bar

Lightgun starts as a menu bar app. The scope and the setup window share one `AppModel` and the same USB sessions. Each 3D view owns its pose and uses the same switch reports as the main window. Camera frames stay out of the menu. A minimised setup window keeps its Dock icon. Closing setup removes the Dock icon unless the user disabled the menu.

Lightgun includes the [BarKit components](../Vendor/BarKit/Sources/BarKit) it uses. [REVISION](../Vendor/BarKit/REVISION) identifies the original development snapshot. All the source files are here, so you can build without fetching that revision or checking out another repository.

The package compiles these files as a Swift 6 target. The build script verifies the file list and checksums against [BarKit.sha256](../scripts/BarKit.sha256). Both app bundles include the [Lightgun licence](../LICENSE), [BarKit licence](../Vendor/BarKit/LICENSE) and [third-party notices](../NOTICE).

## Preview the interface

Build [Lightgun Preview](../README.md#try-lightgun-preview) with ad hoc signing. The preview uses its own bundle identifier, preferences and application support folder. With `--demo`, the input sequence starts on the first menu opening. The demo can be replayed from Settings or the setup toolbar.

For the regular app, the build uses the first Apple Development identity unless you set `LIGHTGUN_SIGN_IDENTITY` to the name or fingerprint of another local signing identity. The build scripts never install or launch the regular app.

Switch to Gun 2 under **Gun controls** and choose **All buttons…**. The matching inspector should open even if setup was closed or minimised. Close setup, then reopen the app from Finder to check the same window is restored.

## Reproduce the README images

Run `sh scripts/render-previews.sh` on a Mac with Metal and a signed-in desktop session. It requires FFmpeg with GIF palette support. It renders offscreen using SwiftUI and the app’s own Metal renderer. It reads no screen contents and needs no physical gun. The loop and thumbnail show the menu. The social preview shows it with zero, one and two guns connected. Each press goes through the simulated serial connection.

The script prints the output path under `build/` and leaves the checked-in images alone. It creates a four-second [README loop](hero.gif), a [still](hero.png) for Reduce Motion, a [square thumbnail](thumbnail.png) and a [social preview](social.png).

## Run the optional tests

The default suite runs without a window or hardware. To exercise the 3D viewer in a temporary test window and benchmark the renderer, follow the [viewer checks](../Model/README.md#check-the-viewer). To generate a recording entirely from simulated input and play it back, run the following commands.

```sh
mkdir -p build
LIGHTGUN_SAMPLE="$PWD/build/test.lgrec" swift test --filter 'sample'
swift run aimreplay build/test.lgrec
```

## Check tracking

```sh
LIGHTGUN_MARK_STUDY=1 swift test -c release --filter MarkStudy
LIGHTGUN_MARK_STUDY=1 LIGHTGUN_STRESS=1 swift test -c release --filter MarkStudy
```

The first run compares a detailed page and a dark screen at three distances. The stress run includes a missing display edge, dim light, rotation and a camera very close to the screen. A frame is accurate if the tracker trusts the match and lands within 1% of the screen width. Startup frames count. These tests cannot reproduce every camera, surface or projector.

The app uses the bundled mesh and texture. Blender is only needed to [rebuild them](../Model/README.md#rebuild-the-assets).

## Working with hardware

When testing with two guns, first verify that each gun follows its own buttons in the inspector. Recoil starts off on each connection. Try both pointer modes and unplug one gun while the other is active. Use the smallest marks that still let the camera reacquire the screen at your normal distance.

A diagnostic recording can contain your screen and camera feed. Keep recordings, settings, signed bundles and local signing material out of source control. Use a simulated reproduction when reporting a problem.

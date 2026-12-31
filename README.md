<p align="center">
  <a href="docs/hero.gif">
    <picture>
      <source media="(prefers-reduced-motion: no-preference)" srcset="docs/hero.gif">
      <img src="docs/hero.png" width="100%" alt="Two Sinden light guns in the Lightgun menu. Simulated button presses move the controls and show a label beside each gun.">
    </picture>
  </a>
</p>

# Lightgun

Lightgun is a [BarKit](https://github.com/danodoesdesign/BarKit) menu bar app for one or two Sinden light guns on macOS. It matches the view from each gun’s camera to the picture on your screen, so you can play without a permanent white border.

## Features

- Drag either gun to rotate it. Pull a trigger or slide the pump to see the matching control move.
- Aim like a mouse, move the pointer only when you click, or use the buttons for keyboard shortcuts.
- Give each player their own crosshair, button mappings and recoil settings.
- For two-player browser games, use one trigger for left click and the other for right click.
- Open setup for calibration, optional tracking marks or photos through the gun’s camera.

## Run it yourself

Use macOS 15 or later and Xcode 26 or later. Both builds work offline.

### Try Lightgun Preview

```sh
sh scripts/build-local.sh --preview
open "build/Lightgun Preview.app" --args --demo
```

Click **Preview** in the menu bar. Watch both simulated guns respond, then open **Gun controls** to try each player’s settings. To repeat the sequence, choose **Settings → Play input demo**.

Preview has its own settings and uses simulated input. It leaves your USB devices, camera, screen and mouse alone.

### Use your own guns

Set up an Apple Development signing identity in Xcode, then run the following commands.

```sh
sh scripts/build-local.sh
open build/Lightgun.app
```

Plug in a gun and click the scope in the menu bar. Choose **Review permissions…** to allow camera and screen access for aiming. Pointer on click and some shortcuts also need permission to send input.

**Open setup…** brings up the full window. Close it to keep playing from the menu bar. The [user guide](docs/using-lightgun.md) covers calibration, two-player controls, permissions and local recordings.

## Local development

Open `Package.swift` in Xcode or use Swift Package Manager. The Metal viewer and [bundled BarKit components](Vendor/BarKit) build from this checkout. The tests simulate the USB protocol, screen and camera.

```sh
sh scripts/check-barkit.sh
swift build
swift test
sh check.sh
```

[Development guide](docs/development.md) · [3D model](Model/README.md) · [Third-party notices](NOTICE)

Lightgun is an independent project. Sinden is the name of the compatible hardware.

[MIT licence](LICENSE)

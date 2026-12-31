# Sinden display model

The two device views share one indexed mesh and one ambient occlusion texture. Both ship in the signed bundle. The normal build requires neither Blender nor a network connection.

The shell, controls and camera are original geometry. Reference material included [Sinden’s product photos](https://www.sindenshop.com/products/sinden-lightgun-with-recoil) and local video of the two controllers. No source photos or video are embedded. This is a visual model with approximate proportions. The trailing USB lead stops at its socket so it can turn freely.

## Licences

You can use [build.py](build.py) and [studio.py](studio.py) under either the [MIT licence](../LICENSE) or the [GNU General Public License, version 3 or later](../LICENSES/GPL-3.0-or-later.txt). Both scripts use [Blender’s Python API](https://www.blender.org/about/license/).

Lightgun loads the generated mesh and texture directly. These assets use the project’s MIT licence. The build script converts lettering from the Mac’s copy of DIN Condensed Bold into geometry. The repository and app contain no font files.

## Rebuild the assets

From the project root, use Blender 5.2 on macOS with the system’s DIN Condensed Bold font.

```sh
/Applications/Blender.app/Contents/MacOS/Blender --background --factory-startup \
  --python-exit-code 1 --python Model/build.py -- --blend
```

This writes `Sinden.mesh` and `SindenOcclusion.png` to `Sources/LightgunModel/Resources`. Keep them together. The UVs in the mesh match the generated atlas. Use `--draft` after the separator for a faster, lower-sample bake while editing.

The optional `--blend` saves `build/Review/Sinden.blend`. Select **Sinden Lightgun** in the Controls collection and expand **Object Properties → Custom Properties**. Slide **Red finish** from 0 for blue to 1 for red. Each input also has a slider from 0 for released to 1 for pressed. F12 renders the current pose. The numeric drivers work with script execution disabled.

## Motion and input

Each `GunSession` publishes its held switches and one counter per press. A tap that starts and ends within a single SwiftUI update still produces a short visual pulse. The same button map feeds the model and the live readout. Preview controls have separate state and no path to the gun, pointer or shortcuts.

The pump switch gives two states. Its 9.4-unit travel is about one third of the spacing between the round buttons, estimated from side views. The circular cap stays still. The trigger turns about its pin, the side buttons depress and the D-pad tips in each direction.

Positions, button indices, transforms and picking share the coordinate system in `ModelPose.swift`. The shader draws the whole controller in one indexed call and adds striped silhouettes for hidden active controls. A fixed camera distance and the swept diameter of the mesh keep the scale constant through a turn. Inactive models use a neutral shader. A paused, covered or settled model stops requesting frames. The camera inspector subscribes to preview frames only while visible. Aim and button handling keep their own queues.

## Check the viewer

```sh
swift test -c release --filter 'DeviceTests|ModelTests'
LIGHTGUN_VERIFY_WINDOWS=1 LIGHTGUN_BENCHMARK=1 swift test -c release --filter 'DeviceTests|ModelTests'
```

Run the second command with your Mac unlocked and its display awake. The display link needs a screen refresh to draw the first frame. The test briefly opens a window, sends local mouse events to the model and checks visibility changes. The Swift Testing host supplies the window visibility notifications. The GPU benchmark measures 160 pairs of 760 × 800 surfaces after warm-up, with display presentation excluded. To write stills from Metal, set `LIGHTGUN_STILLS` to an existing folder.

For the final hardware check, hold the trigger on one gun while pulling the pump on the other. Release them independently, then check the four side buttons and each D-pad direction against their labels. Use the button-learning control if a gun reports a different order.

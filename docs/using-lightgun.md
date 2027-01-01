# Using Lightgun

## Connect a gun

Build and open the regular app from the [README](../README.md#use-your-own-guns). Click the scope in the menu bar and plug a Sinden light gun into USB.

Choose **Review permissions…** or **Open setup… → Global settings → Permissions**. Allow Camera and Screen & System Audio Recording so the app can compare the gun’s view with the display. For Pointer on click and advanced shortcuts, allow **Clicking and shortcuts** too. Reopen Lightgun if macOS asks.

**Open setup…** shows the full window and puts Lightgun in the Dock. Closing it leaves the guns running in the menu bar. Choose **Quit Lightgun** to disconnect them.

## Use the menu bar

Click the scope icon to see which guns are connected. A single gun gets the whole width. With two guns, each has its own power switch and live button labels. Drag either model to rotate it.

- **Gun controls** lets you choose a gun and change its mode, crosshair, trigger and pump. Choose **All buttons…** to open the rest of that gun’s mappings.
- The **…** beside a gun opens its inspector directly. Click the gun’s name to see the firmware version.
- **Settings** lets you choose a menu bar icon, hide it when disconnected or launch Lightgun at login. Launch at login is available only in the regular app.
- **Refresh** checks the connected devices and cameras. It keeps your controls in place.

If the scope is hidden, open Lightgun again from Finder or Spotlight. If you removed the icon, Lightgun stays in the Dock. To bring the icon back, turn on **Global settings → Menu Bar → Show in menu bar**.

## Set up your controls

In the main window, both guns stay in view. A connected, active gun turns slowly in its own colour. An inactive gun stays still and grey. Drag a model to turn it in any direction. It resumes spinning after a short pause. Reduce Motion keeps it still.

Click a gun or **Configure** to open the inspector on the right. With two guns connected, use the tabs at the top of the inspector to switch guns. Each has its own settings.

- **General** sets the name, colour and mode. *Aim and click* moves the macOS pointer with your aim. *Pointer on click* leaves the pointer free until you click or drag. *Controller* uses the buttons for shortcuts. *Take pictures* uses the gun as a camera.
- **Buttons** shows live presses. Point at a control to identify it. Hold it on the model or click its name in the list to preview the movement. A striped highlight shows a hidden control. The pump reports two states, so its travel is approximate. Previews leave the pointer, keyboard and kick alone.

## Choose a crosshair and line up the sights

**Crosshair** lets you choose a design, shrink it to 25% or turn it off for this gun. Shots leave no mark unless you enable *Show where each shot lands*. The dot then lasts half a second.

**Aim** helps line up the sights. **Camera** in the inspector shows the camera feed and tracking tools. **Kick** starts off each time the gun connects.

## Keyboard controls

With the model focused, arrow keys rotate it, Space pauses or resumes, and Escape returns to the starting view. Press ⌃⌥⌘G to turn every gun off or on.

## Take a photo

**Camera** in the window toolbar temporarily switches the selected gun to photo mode. Choose a gun, then pull the trigger or click the shutter. You can mirror the preview, set a timer and review recent shots. **Done** restores the previous mode. The other gun can keep aiming.

**Auto** adjusts exposure as the light changes. Drag the slider to switch to **Manual**, or choose **Manual** to hold the current exposure. Shorter times reduce motion blur. Longer times brighten the picture, up to 16.6 ms. The frame rate shows how many frames the camera sends each second.

Each gun remembers its own photo setting. You can also change it in the **Camera** inspector in *Take pictures* mode. Aiming keeps its separate exposure settings.

## Set up the screen

Changes in **Global settings** apply to both guns. **Screen** controls the displays and marks the cameras use for tracking. **Permissions** covers the whole app.

- Choose **Use small marks** for six edge dots at 70% size, shown only when needed. **Preview for 5 seconds** shows their actual size on your selected displays. Drag **Mark size** to adjust them from 55% to 100%. Smaller marks are harder to see at a distance.
- Try **Corners** with the entire screen in view. For a dark game or a projector, increase the size or try **Targets** if tracking drops out. **None** leaves the screen clear and relies on the picture alone.

## Play together

For a two-player web game, set both guns to *Pointer on click*, with one trigger on Left click and the other on Right click. The pointer stays hidden after a shot until you move the mouse. A game that draws its own cursor can still show the shared pointer jumping.

## Find your files

Lightgun saves settings and test recordings in `~/Library/Application Support/Lightgun`. Pictures go in `~/Pictures/Lightgun`. A test recording can include your screen and camera feed. Review it before sharing it.

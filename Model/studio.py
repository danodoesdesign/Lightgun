# SPDX-License-Identifier: MIT OR GPL-3.0-or-later
# See ../LICENSE and ../LICENSES/GPL-3.0-or-later.txt

"""Optional editable display rig and studio camera for the Blender file."""

import bpy
from mathutils import Vector


def bind(owner, path, index, control, key, multiplier, bias=0):
    # Numeric drivers only. The saved file never needs a Python script.
    curve = owner.driver_add(path, index)
    variable = curve.driver.variables.new()
    variable.name = "amount"
    variable.type = "SINGLE_PROP"
    variable.targets[0].id = control
    variable.targets[0].data_path = f'["{key}"]'
    curve.driver.expression = f"{bias} + amount * ({multiplier})"


def save_study(scene, materials, target):
    parts = list(scene.objects)
    controls = bpy.data.collections.new("Controls")
    studio = bpy.data.collections.new("Studio")
    scene.collection.children.link(controls)
    scene.collection.children.link(studio)

    def empty(name, point=(0, 0, 0)):
        item = bpy.data.objects.new(name, None)
        controls.objects.link(item)
        item.empty_display_type = 'PLAIN_AXES'
        item.empty_display_size = 4
        item.location = point
        return item

    device = empty("Sinden Lightgun")
    device.empty_display_size = 45

    def slider(key, hint):
        device[key] = 0.0
        device.id_properties_ui(key).update(min=0.0, max=1.0, default=0.0, description=hint)

    slider("Red finish", "0 for blue, 1 for red. Use material preview or render to see the paint.")
    for i, red in [(0, (.877, .009, .014)), (1, (.525, .006, .008)), (9, (.985, .014, .018))]:
        material = materials[i]
        socket = material.node_tree.nodes.get("Principled BSDF").inputs['Base Color']
        for c, value in enumerate(red):
            blue = socket.default_value[c]
            bind(socket, "default_value", c, device, "Red finish", value - blue, blue)
            bind(material, "diffuse_color", c, device, "Red finish", value - blue, blue)

    joints = []
    # Index, axis and travel agree with the Metal pose. Blender uses Z up.
    pad = (-7.77, -16, 18.2)
    for label, pivot, axis, distance, rotate in [
        ("Trigger", (36, 0, 12), 1, -.251, True),
        ("Front left", (-74.54, -17, 19.9), 1, 1.32, False),
        ("Rear left", (-46.1, -17, 19.9), 1, 1.32, False),
        ("Front right", (-74.54, 17, 19.9), 1, -1.32, False),
        ("Rear right", (-46.1, 17, 19.9), 1, -1.32, False),
        ("D-pad up", pad, 0, -.14, True),
        ("D-pad down", pad, 0, .14, True),
        ("D-pad left", pad, 2, -.14, True),
        ("D-pad right", pad, 2, .14, True),
        ("Pump", (-116.4, 0, 4.6), 0, 9.4, False),
    ]:
        slider(label, "0 for released, 1 for pressed")
        joint = empty(label + " travel", pivot)
        joint.parent = device
        bind(joint, "rotation_euler" if rotate else "location", axis, device, label,
             distance, 0 if rotate else pivot[axis])
        joints.append(joint)

    for obj in parts:
        key = obj["button"]
        obj.parent = device if key == 255 else joints[key]
        obj.location = -obj.parent.location

    # Leave the file framed and lit, including when loaded with F12.
    def aim(name, block, point):
        item = bpy.data.objects.new(name, block)
        studio.objects.link(item)
        item.location = Vector(point)
        item.rotation_euler = (-item.location).to_track_quat('-Z', 'Y').to_euler()
        return item

    camera = aim("Side view", bpy.data.cameras.new("Camera"), (-342, -644, 154))
    camera.data.lens = 81
    camera.data.clip_end = 5000
    scene.camera = camera
    for name, point, width, strength, color in [
        ("Softbox", (-200, -245, 390), 340, 3200000, (1, .93, .88)),
        ("Fill", (240, -370, 110), 260, 1700000, (.86, .91, 1)),
        ("Rim", (315, 320, 370), 370, 4900000, (.95, .96, 1)),
        ("Front", (-330, 160, 40), 280, 2150000, (.91, .94, 1)),
    ]:
        light = bpy.data.lights.new(name, 'AREA')
        light.energy = strength
        light.color = color
        light.shape = 'RECTANGLE'
        light.size = width
        light.size_y = width / 2
        aim(name, light, point)

    scene.render.resolution_x = 1680
    scene.render.resolution_y = 1260
    scene.render.resolution_percentage = 100
    scene.render.image_settings.color_mode = 'RGBA'
    scene.render.film_transparent = True
    scene.cycles.samples = 32
    scene.cycles.use_denoising = True
    for obj in scene.objects:
        obj.select_set(False)
    device.select_set(True)
    bpy.context.view_layer.objects.active = device
    for screen in bpy.data.screens:
        for area in screen.areas:
            if area.type == 'VIEW_3D':
                view = area.spaces.active
                view.region_3d.view_location = (0, 0, 0)
                view.region_3d.view_distance = 382
                view.region_3d.view_rotation = camera.rotation_euler.to_quaternion()
                view.clip_end = 5000
                view.overlay.show_overlays = False
                view.shading.light = 'STUDIO'
                view.shading.color_type = 'MATERIAL'
                view.shading.show_cavity = True
                view.shading.cavity_type = 'BOTH'
    target.parent.mkdir(parents=True, exist_ok=True)
    bpy.ops.wm.save_as_mainfile(filepath=str(target), compress=True)

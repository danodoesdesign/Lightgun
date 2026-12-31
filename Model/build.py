# SPDX-License-Identifier: MIT OR GPL-3.0-or-later
# See ../LICENSE and ../LICENSES/GPL-3.0-or-later.txt

"""Build the Sinden controller's display mesh in Blender 5.2, with no add-ons.

Run from the repository root. All measurements are relative to the shell.
In a left-hand side view, x increases from the lens to the back, y down
from the sights and z towards the viewer. Keep the controls separate in
the editable scene. The app uses one indexed mesh and animates it on the GPU.
"""

import math
from pathlib import Path
import struct
import sys

import bmesh
import bpy

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "Sources/LightgunModel/Resources/Sinden.mesh"
DRAFT = "--draft" in sys.argv
bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
scene.unit_settings.system = 'NONE'
scene.render.engine = 'CYCLES'
scene.world = bpy.data.worlds.new("Studio")
scene.world.color = (0.42, 0.42, 0.42)

# Material order is shared with the shader. Secondary shades are tinted
# along with the shell. The occlusion atlas is generated from geometry alone.
PALETTE = [
    ("Shell", (0.012, 0.18, 0.78), 0.32),
    ("Inset", (0.009, 0.116, 0.55), 0.41),
    ("Switches", (0.012, 0.014, 0.018), 0.31),
    ("Orange collar", (1, 0.078, 0.003), 0.27),
    ("Recess", (0.004, 0.005, 0.009), 0.46),
    ("Steel", (0.057, 0.061, 0.076), 0.25),
    ("Optical glass", (0.014, 0.025, 0.042), 0.08),
    ("Lens reflection", (0.35, 0.64, 0.84), 0.12),
    ("Pad markings", (0.085, 0.09, 0.097), 0.42),
    ("Raised detail", (0.016, 0.215, 0.87), 0.32),
]
SHELL, INSET, BLACK, ORANGE, DARK, METAL, GLASS, GLINT, ICON, RAISED = range(len(PALETTE))
MATERIALS = []
for name, color, roughness in PALETTE:
    mat = bpy.data.materials.new(name)
    mat.diffuse_color = (*color, 1)
    if not mat.node_tree:
        mat.use_nodes = True
    shader = mat.node_tree.nodes.get("Principled BSDF") if mat.node_tree else None
    if shader:
        shader.inputs["Base Color"].default_value = (*color, 1)
        shader.inputs["Roughness"].default_value = roughness
    mat.roughness = roughness
    mat.metallic = 0.62 if name == "Steel" else 0
    MATERIALS.append(mat)

# Stable GunButton.rawValue order. 255 identifies non-moving parts.
TRIGGER, FL, RL, FR, RR, UP, DOWN, LEFT, RIGHT, PUMP = range(10)
FIXED = 255
groups = {}
def group(name):
    global collection
    if name not in groups:
        groups[name] = bpy.data.collections.new(name)
        scene.collection.children.link(groups[name])
    collection = groups[name]


def world(p):
    x, y, z = p
    return (x - 122, -z, 81 - y)


def metal(p):
    return (p[0], p[2], -p[1])


def shape(name, verts, faces, mat=SHELL, key=FIXED):
    mesh = bpy.data.meshes.new(name)
    mesh.from_pydata([world(v) for v in verts], [], faces)
    bm = bmesh.new()
    bm.from_mesh(mesh)
    bmesh.ops.remove_doubles(bm, verts=list(bm.verts), dist=0.0001)
    bmesh.ops.recalc_face_normals(bm, faces=list(bm.faces))
    bm.to_mesh(mesh)
    bm.free()
    mesh.update()
    obj = bpy.data.objects.new(name, mesh)
    collection.objects.link(obj)
    mesh.materials.append(MATERIALS[mat])
    obj["finish"] = mat
    obj["button"] = key
    return obj


def apply(obj, modifier):
    with bpy.context.temp_override(object=obj, active_object=obj):
        bpy.ops.object.modifier_apply(modifier=modifier.name)


def cut(obj, cutter):
    # The exact solver keeps shallow indents and the curved holes watertight.
    mod = obj.modifiers.new("Recess", 'BOOLEAN')
    mod.object = cutter
    mod.operation = 'DIFFERENCE'
    mod.solver = 'EXACT'
    apply(obj, mod)
    bpy.data.objects.remove(cutter, do_unlink=True)
    return obj


def finish(obj, bevel=0.0, segments=3, angle=32):
    if bevel:
        mod = obj.modifiers.new("Mould radius", 'BEVEL')
        mod.width = bevel
        mod.segments = segments
        mod.use_clamp_overlap = False
        mod.limit_method = 'ANGLE'
        mod.angle_limit = math.radians(angle)
        mod.harden_normals = True
        apply(obj, mod)
    # Preserve planar faces beside blends and chamfers.
    bm = bmesh.new()
    bm.from_mesh(obj.data)
    for f in bm.faces:
        f.smooth = True
    for e in bm.edges:
        e.smooth = e.calc_face_angle(0) < math.radians(48)
    bm.to_mesh(obj.data)
    bm.free()
    obj.data.update()
    normal = obj.modifiers.new("Surface", 'WEIGHTED_NORMAL')
    normal.keep_sharp = True
    normal.weight = 75
    apply(obj, normal)
    return obj


def loft(name, rings, mat=SHELL, key=FIXED, loop=False):
    n = len(rings[0])
    verts = [p for ring in rings for p in ring]
    faces = []
    for i in range(len(rings) - (not loop)):
        a, b = i * n, ((i + 1) % len(rings)) * n
        for j in range(n):
            k = (j + 1) % n
            faces.append((a + j, a + k, b + k, b + j))
    if not loop:
        faces += [list(reversed(range(n))), list(range(len(verts) - n, len(verts)))]
    return shape(name, verts, faces, mat, key)


def slab(name, path, low, high, mat=SHELL, key=FIXED, axis=2):
    def plane(u, v, z):
        return ((z, u, v), (u, z, v), (u, v, z))[axis]
    return loft(name, [[plane(u, v, z) for u, v in path] for z in sorted((low, high))], mat, key)


def box(name, x, y, z, dx, dy, dz, mat=SHELL, key=FIXED):
    a, b = dx * .5, dy * .5
    return slab(name, [(x-a, y-b), (x+a, y-b), (x+a, y+b), (x-a, y+b)], z-dz/2, z+dz/2, mat, key)


def arc(x, y, rx, ry, a, b, steps=8):
    angles = [math.radians(a + (b-a)*i/steps) for i in range(steps+1)]
    return [(x+rx*math.cos(t), y+ry*math.sin(t)) for t in angles]


def bezier(a, b, c, d, steps=12):
    def at(t):
        return tuple((1-t)**3*v + 3*(1-t)**2*t*w + 3*(1-t)*t*t*x + t**3*y
                     for v, w, x, y in zip(a, b, c, d))
    return [at(i/steps) for i in range(steps+1)]


def rounded(x0, y0, x1, y1, r, steps=6):
    return (arc(x1-r, y0+r, r, r, -90, 0, steps) + arc(x1-r, y1-r, r, r, 0, 90, steps)
            + arc(x0+r, y1-r, r, r, 90, 180, steps) + arc(x0+r, y0+r, r, r, 180, 270, steps))


def circle(x, y, r, n=32):
    return arc(x, y, r, r, 0, 360, n)[:-1]


def revolve(name, x, y, z, profile, mat=SHELL, key=FIXED, axis=0, n=52, loop=False):
    def point(dist, u, v):
        return ((x+dist, y+u, z+v), (x+u, y+dist, z+v), (x+u, y+v, z+dist))[axis]
    return loft(name, [[point(d, u, v) for u, v in circle(0, 0, r, n)] for d, r in profile], mat, key, loop)


def rounded_side(name, points, depth, radius, mat=SHELL, key=FIXED):
    return finish(slab(name, points, -depth, depth, mat, key), radius, 4)


def screw(x, y, z, r, axis=2, sign=-1, key=FIXED):
    def disc(label, start, end, width, finish_id):
        return revolve(label, x, y, z, [(start*sign, width), (end*sign, width)], finish_id, key, axis, 20)
    disc("Shadow in screw hole", -0.22, 0.02, r, DARK)
    finish(disc("Recessed screw", 0.01, 0.23, r*.74, METAL), .085, 2)
    for a, b in ((.99, .25), (.25, .99)):
        dims = (a*r, .06, b*r) if axis == 1 else (a*r, b*r, .06)
        pos = [x, y, z]
        pos[axis] += sign*.24
        box("Cross drive", *pos, *dims, DARK, key)


def text_on_side(side):
    curve = bpy.data.curves.new("Lettering", 'FONT')
    curve.body = "SINDEN  LIGHTGUN"
    curve.font = bpy.data.fonts.load("/System/Library/Fonts/Supplemental/DIN Condensed Bold.ttf")
    curve.size = 10.0
    curve.resolution_u = 3
    curve.extrude = .25
    curve.bevel_depth = .04
    curve.bevel_resolution = 1
    ob = bpy.data.objects.new("Type", curve)
    collection.objects.link(ob)
    deps = bpy.context.evaluated_depsgraph_get()
    mesh = bpy.data.meshes.new_from_object(ob.evaluated_get(deps))
    bpy.data.objects.remove(ob, do_unlink=True)
    x0, x1 = (f(v.co.x for v in mesh.vertices) for f in (min, max))
    y0, y1 = (f(v.co.y for v in mesh.vertices) for f in (min, max))
    for v in mesh.vertices:
        x, y, z = v.co
        v.co = world((94.5 + side*((x-x0)/(x1-x0)-.5)*59.8, 40.9 - (y-y0)/(y1-y0)*6.68, side*(20.86+z)))
    mesh.update()
    label = bpy.data.objects.new("Embossed Sinden Lightgun", mesh)
    collection.objects.link(label)
    mesh.materials.append(MATERIALS[RAISED])
    label["finish"], label["button"] = RAISED, FIXED


# The two halves share a single contour. The differing control recesses and
# mouldings on the two faces are intentionally not mirror copies.
group("Housing")
grip = (
    [(124, 54), (236, 53), (236, 61)]
    + bezier((236, 61), (191, 63), (248, 123), (244, 158), 27)
    + bezier((244, 158), (244, 162.5), (242, 164.4), (236, 164.6), 6)
    + [(191, 164.6)]
    + bezier((191, 164.6), (182, 164), (184.5, 160), (183, 151))
    + bezier((183, 151), (182, 140), (173, 118), (168.8, 104))
    + bezier((168.8, 104), (164, 89), (162, 79), (156, 76))
    + bezier((156, 76), (150, 72), (139, 72), (124, 72))
)
handle = slab("Rounded grip and frame", grip, -13.6, 13.6)
finish(handle, 4, 6)
for y, x in [(114, 172.9), (134, 179.25)]:
    rib = (bezier((x+2, y-5), (x, y-2), (x-7, y+2), (x+5, y+2))
           + [(x+6, y), (x+4, y-4)])
    rounded_side("Finger rest", rib, 9.66, .65)

# Inset perimeter line follows the bend of the grip and the two fasteners.
panel = ([(182, 72), (202, 72), (202, 64), (215, 64)]
         + bezier((215, 64), (194, 92), (230, 132), (232.5, 148.1), 24)
         + arc(229.2, 154.9, 6.8, 6.8, -74, -195, 21)
         + [(222.6, 158.5), (195.5, 158.5)]
         + bezier((195.5, 158.5), (195, 139), (180.1, 113), (172.2, 83.9), 18)
         + [(175.6, 83.4)] + arc(175.6, 77, 6.4, 6.4, 90, -8, 14))
for side in [-1, 1]:
    slab("Grip outline", panel, side*13.52, side*13.67, INSET)
    center = (203, 111)
    relief = [(center[0]+(x-center[0])*.961, center[1]+(y-center[1])*.981) for x,y in panel]
    finish(slab("Grip detail", relief, side*13.55, side*13.98), .19, 2)

for x, y in [(175.5, 77), (229.2, 154.9)]:
    cut(handle, slab("Hole", circle(x, y, 3.35), -16, -9.8))
    screw(x, y, -9.88, 3.29)
    # The shadow at the mouth of a deep countersink remains visible at
    # the oblique angle used when the controller first appears.
    revolve("Grip socket", x, y, 0, [(-13.61, 3.38), (-13.61, 3.22),
            (-9.86, 3.14), (-9.86, 3.36)], DARK, axis=2, n=32, loop=True)
# A dark opening for the USB lead. Omit the trailing cable for free rotation.
cut(handle, slab("Cord aperture", circle(211, 0, 3.55), 160.1, 167, axis=1))
revolve("Cable socket", 211, 160.2, 0, [(0, 3.51), (3.4, 3.47), (4, 2.7)], DARK, axis=1, n=28)
revolve("Cord end", 211, 163.5, 0, [(0, 2.5), (2.1, 2.5), (2.55, 2.2)], BLACK, axis=1, n=28)

# A real hole through the guard, a curved blade and its pivot. The casing
# encloses the pivot throughout the stroke.
guard = ([(121, 63), (123, 89)] + arc(134.5, 89, 11.5, 12, 180, 90)
         + [(154, 101)] + bezier((154, 101), (161, 101), (164, 96), (172, 102))
         + [(172, 66), (160, 71)]
         + bezier((160, 71), (167, 88), (164, 96), (154, 96.3))
         + [(134.5, 96.3)] + arc(134.5, 89, 7.3, 7.3, 90, 180) + [(127.2, 63)])
rounded_side("Trigger guard", guard, 6.05, 1.22)
trigger = (bezier((154.5, 69), (154, 80.2), (150.5, 85.5), (146, 90.8))
           + arc(147, 91.3, 1.16, 1.1, 207, 61, 5)
           + bezier((147.56, 92.26), (154, 89), (160, 81), (161.5, 69)))
rounded_side("Trigger", trigger, 4.72, .54, BLACK, TRIGGER)
for s in [-1, 1]:
    groove = (bezier((157.4, 73), (156.6, 80.4), (153.7, 85), (149.6, 89.4))
              + bezier((149.6, 89.4), (155.2, 84.8), (158.3, 78.8), (158.9, 73)))
    slab("Trigger fluting", groove, s*4.68, s*4.84, DARK, TRIGGER)

# A narrow frame bridges the grip and underbarrel. The pump runs along
# this lower web. The round cap under the camera stays on the housing.
face = ([(10.6, 32), (136, 37), (133, 64)]
        + arc(125, 64, 8, 7, 0, 90) + [(124.5, 71), (124.5, 84), (11.5, 84)])
frame = slab("Button housing", face, -14.94, 14.94)
finish(frame, .92, 4)
cut(frame, slab("Hole", circle(122.3, 69.2, 2.48), -17, -11.54))
screw(122.3, 69.2, -11.58, 2.43)
revolve("Pump runner", 0, 76.4, 0, [(6.8, 10.15), (126.4, 10.15), (127.6, 9.6)], SHELL, n=52)
revolve("Runner shadow", 0, 76.4, 0, [(5.95, 9.7), (8.5, 9.85)], INSET)
revolve("Front plug", 0, 76.4, 0, [(1.38, 1), (1.66, 3.25), (2.55, 5.5), (3.8, 6.94), (4.68, 7.29), (4.91, 8.64),
        (5.18, 8.92), (6.31, 8.92), (6.51, 9.48), (11, 9.47)])
revolve("Runner axle", 126, 80, 0, [(0, 1.36), (1.53, 1.35)], DARK, n=18)

group("Pump")
# Side grooves continue all the way across the underside. Each depression
# is cut through a rounded bottom corner to avoid painted-on stripes.
pump_side = [(5.6, 76.1), (16.2, 69.6), (21.2, 69.6), (36.1, 80.1), (116.2, 80.1),
             (116.2, 95.8), (104.8, 108.4), (5.6, 108.4)]
pump = slab("Sliding pump", pump_side, -17.98, 17.98, SHELL, PUMP)
# Sculpt the round-overs with the same section on each end.
def outside_section(start, side):
    return [(u, side*v) for u,v in (arc(start, 10.48, 7.5, 7.5, 0, 90, 10)
            + [(100, 21), (112, 21), (112, 10.48)])]
for s in [-1, 1]:
    cut(pump, slab("Radius", outside_section(100.9, s), 3, 120, axis=0))
cut(pump, slab("Sleeve", circle(76.4, 0, 10.57, 52), 1, 120, axis=0))
for i in range(5):
    x = 23.8 + 16.2*i
    for s in [-1, 1]:
        cut(pump, slab("Reed", rounded(x-3.34, 92.8, x+3.34, 114.8, 1.82, 4), s*15.48, s*21.5))
    cut(pump, box("Underside", x, 109.92, 0, 6.68, 8.24, 35))
for x in [56.2, 88.6]:
    cut(pump, slab("Fixing", circle(x, 0, 2.32), 102.1, 109, axis=1))
    screw(x, 102.18, 0, 2.28, 1, 1, PUMP)
finish(pump, .52, 3)
for s in [-1, 1]:
    for i in range(5):
        x = 23.8 + 16.2*i
        slab("Grip groove", rounded(x-3.23, 92.96, x+3.23, 103.9, 1.8, 3),
             s*15.4, s*15.55, INSET, PUMP)

group("Slide")
# Broad planes on top and narrow bevels on each side catch the moving light.
side_profile = ([(9.2, 17), (227.5, 17), (229.3, 27), (229.3, 57.7), (190, 57.7), (190, 60.5),
                 (131.1, 60.5)] + arc(119.7, 60.5, 11.4, 11.4, 0, -90, 12)
                + [(42.6, 49.1)] + arc(42.6, 57.8, 8.7, 8.7, -90, -173, 10)
                + [(21.4, 56.8), (9.2, 50.3)])
slide = slab("Slide", side_profile, -18.4, 18.4)
for s in (-1, 1):
    for i in range(3):
        x = 19.25+10.4*i
        slot = [(u+(v-28)*.37, v) for u, v in rounded(x-3.16, 28, x+3.16, 46.5, 3.05, 7)]
        cut(slide, slab("Cut diagonal", slot, s*15.96, s*20))
        slab("Vent bed", slot, s*15.96, s*16, INSET)
    cut(slide, slab("Shoulder", [(9, s*21), (9, s*10.8), (17, s*13.92),
                                  (24.5, s*18.4), (24.5, s*21)], 6, 239, axis=0))
    cut(slide, box("Step for rear ribs", 177.5, 20, s*19.5, 58.4, 24.4, 12.5))
for x in [28, 137]:
    cut(slide, slab("Top socket", circle(x, -15.2, 2.25), 9, 23.7, axis=1))
    screw(x, 23.69, -15.2, 2.22, 1, -1)
finish(slide, .54, 3)
# Rail, front post and split rear sight.
finish(box("Rail base", 118.65, 15.1, 0, 218.9, 5.9, 12.4), .54)
rail_section = [(14.6,-7.15), (14.6,7.15), (11.9,10.66), (10.7,10.66),
                (9.8,9.66), (9.8,-9.66), (10.7,-10.66), (11.9,-10.66)]
finish(slab("Continuous rail", rail_section, 8.4, 226.9, axis=0), .29, 2)
for i in range(20):
    x = 20.8 + i*9.76
    profile = [(10.42,-10), (10.42,10), (9.18,10), (6.55,7.1), (6.55,-7.1), (9.18,-10)]
    finish(slab("Rail tooth", profile, x-2.25, x+2.25, axis=0), .32, 2)

rounded_side("Front sight base", [(2.45, 6.7), (13.74,6.7), (13.74,20.9), (2.45,20.9)], 6.41, .52)
rounded_side("Front blade", [(3.4, 7), (5, 1.2), (12.5, 1.2), (12.5, 9)], 1.64, .35)
rounded_side("Rear sight base", [(210.4, 8), (221.5, 8), (221.5, 18.4), (210.4, 18.4)], 11, .66)
for s in [-1,1]:
    finish(slab("Rear sight", [(209.4,9.32), (213.6, 1), (220.44,1), (220.44,9.32)],
                s*1.74, s*8.65), .64)

tail = rounded_side("Back plate", [(211,17),(229.2,17),(242,29),(242,59.5),(211,59.5)], 15.27, 1.16)
cut(tail, slab("Casing hole", circle(234.2, 40.7, 3.91), -17, -10.45))
screw(234.2, 40.7, -10.52, 3.85)
spur = [(229.5, 21.7), (244.7, 20.8)] + arc(244.7,25.3,4.5,4.5,-90,40) + [(239.2,39.1)]
rounded_side("Rear spur", spur, 5.1, 1.25)
for s in [-1,1]:
    for i in range(6):
        x = 153.55+i*9.19
        finish(slab("Rear rib", [(17, s*12),(17, s*15.22),(24.2, s*18.75),
                    (33.6, s*18.75),(33.6, s*12)], x-3.17, x+3.17, axis=0), 1.3, 3)
    flank = [(146.3, 32.2), (207.2, 32.2), (207.2, 24.4), (225.9, 24.4),
             (225.9, 50.3), (171.2, 50.3), (160.5, 60.5), (146.3, 60.5)]
    piece = slab("Stippled cover", flank, s*17.65, s*20.2)
    for row, n in enumerate([5, 6]):
        for i in range(n):
            x, y = 151.9 + 9.62*i + (1-row)*4.81, 37.66 + 7.7*row
            cut(piece, slab("Dimple", circle(x, y, 2.48, 20), s*18.74, s*22.5))
            slab("Dimple bed", circle(x, y, 2.46, 20), s*18.74, s*18.8, INSET)
    finish(piece, .37, 2)
    for i in range(9):
        finish(box("Undercut bars", 173.55+5.74*i, 52.4, s*18.64, 2.48, 5.12, 1.86), .63, 3)
    # Decorative raised mouldings above the grip are not active switches.
    finish(slab("Tab", [(146,60),(159.6,60),(159.6,68.25),(146,68.25)],
                s*12.12, s*16.83), .54)
    finish(slab("Release texture", [(170,61),(195,61),(195,68),(170,69.9)],
                s*13.42, s*16.63), .52)
    for i in range(3):
        finish(box("Release grooves", 172.36+3.8*i, 65, s*16.35, 2.41, 8.71, 4.2), .39, 2)
    badge = [(56.4,35.7),(59.21,32.79),(129.4,32.79),(132.35,35.7),
             (132.35,39.71),(129.4,42.6),(59.21,42.6),(56.4,39.71)]
    finish(slab("Nameplate", badge, s*18.06, s*20.74), .76, 3)
    text_on_side(s)

group("Camera")
revolve("Collar", 0, 36.88, 0,
        [(0, 16.8), (.12, 17.34), (.48, 17.72), (10.56, 17.72), (10.56, 14.84), (.32, 14.84), (0, 15.05)],
        ORANGE, n=80, loop=True)
revolve("Socket", 0, 36.88, 0,
        [(.66,14.94), (.66,13.9), (1.4,13.33), (3,13.25), (3.2,13.56), (8.1,13), (8.93,12.52), (9.4,14.94)],
        SHELL, n=80, loop=True)
revolve("Camera well", 0, 36.88, 0, [(7.76,12.87),(9.5,13.4)], DARK, n=64)
revolve("Lens mount", 0, 36.88, 0, [(5.58,6.97),(6.5,7.65),(8.4,7.86),(8.4,5.9),(5.58,5.9)],
        METAL, n=64, loop=True)
revolve("Lens", 0, 36.88, 0, [(4.22,.37),(4.31,2.8),(4.5,4.1),(5.28,5.43),(6.02,6.16),(7,6.23)], GLASS, n=64)
revolve("Coating", 0, 36.88, 0, [(4.34,3.34),(4.33,3.44),(4.5,3.47),(4.5,3.34)], METAL, n=54, loop=True)
revolve("Lens glint", 4.26,35.18,2.27, [(-.16,.2),(-.11,.44),(.1,.55)], GLINT, n=20)

group("Buttons")
for s, front, rear in [(1,FL,RL), (-1,FR,RR)]:
    for x, key in [(47.46,front), (75.9,rear)]:
        def cap(name, points, mat, button=FIXED):
            return revolve(name, x, 61.1, 0, [(s*d,r) for d,r in points], mat, button, 2, 36)
        cap("Button bezel", [(14.85,6.48), (15.3,6.39), (15.58,6.02), (15.58,5.4), (14.88,5.38)], DARK)
        cap("Action button", [(14.15,5.87),(16.14,5.87),(16.6,5.58),(16.86,4.85),(16.97,3.18),(17.06,.74)], BLACK, key)

# The D-pad is on the left face only. Tilt one arm for each direction,
# keeping the center fixed and diagonals independent.
cx, cy = 114.23, 62.8
finish(box("D-pad pivot",cx,cy,15.63,6.1,6.1,2.9,BLACK),.37)
for key, dx, dy in [(UP,0,-1),(DOWN,0,1),(LEFT,-1,0),(RIGHT,1,0)]:
    def tab(p):
        return [(cx+dx*u-dy*v, cy+dy*u+dx*v) for u,v in p]
    path = tab([(2.78,-3),(10.9,-3),(10.9,3),(2.78,3)])
    finish(slab("D-pad rocker", path, 14.86,17.19,BLACK,key),.28,2)
    mark = tab([(9.93,0),(6.46,-1.98),(6.46,1.98)])
    finish(slab("Arrow",mark,17.08,17.44,ICON,key),.13,2)

def bake(objects):
    """Pack a UV atlas and bake local ambient occlusion onto it.

    Copy surfaces into a temporary object in loop order. Move the pump
    clear while baking, so a slide cannot leave its shadow behind.
    """
    positions, faces, normals, starts = [], [], [], {}
    for obj in objects:
        mesh = obj.data
        base = len(positions)
        starts[obj.name] = len(normals)
        shift = 320 if obj["button"] == PUMP else 0
        positions.extend((v.co.x + shift, v.co.y, v.co.z) for v in mesh.vertices)
        faces.extend([base + i for i in f.vertices] for f in mesh.polygons)
        normals.extend(n.vector[:] for n in mesh.corner_normals)
        obj.hide_render = True
        obj.select_set(False)

    geo = bpy.data.meshes.new("Bake")
    geo.from_pydata(positions, [], faces)
    geo.update()
    geo.normals_split_custom_set(normals)
    target = bpy.data.objects.new("Bake", geo)
    scene.collection.objects.link(target)
    target.select_set(True)
    bpy.context.view_layer.objects.active = target
    geo.uv_layers.new()
    bpy.ops.object.mode_set(mode='EDIT')
    bpy.ops.mesh.select_all(action='SELECT')
    bpy.ops.uv.smart_project(angle_limit=math.radians(68), island_margin=.0027,
                             correct_aspect=False, margin_method='ADD', area_weight=.1)
    bpy.ops.object.mode_set(mode='OBJECT')
    texcoords = [tuple(round(65535 * min(1, max(0, f))) for f in uv.vector)
                 for uv in geo.uv_layers.active.uv]
    assert len(texcoords) == len(normals)

    mat = bpy.data.materials.new("Bake AO")
    if not mat.node_tree:
        mat.use_nodes = True
    geo.materials.append(mat)
    nodes = mat.node_tree.nodes
    nodes.clear()
    img = bpy.data.images.new("Occlusion", width=2048, height=2048, alpha=False)
    img.colorspace_settings.name = 'Non-Color'
    texture = nodes.new('ShaderNodeTexImage')
    texture.image = img
    ao = nodes.new('ShaderNodeAmbientOcclusion')
    ao.inputs['Distance'].default_value = 14
    ao.samples = 6 if DRAFT else 48
    emit = nodes.new('ShaderNodeEmission')
    output = nodes.new('ShaderNodeOutputMaterial')
    mat.node_tree.links.new(ao.outputs['Color'], emit.inputs[0])
    mat.node_tree.links.new(emit.outputs[0], output.inputs['Surface'])
    nodes.active = texture
    scene.cycles.samples = 1 if DRAFT else 5
    scene.cycles.use_denoising = False
    bpy.ops.object.bake(type='EMIT', margin=5, margin_type='EXTEND')
    scene.render.image_settings.file_format = 'PNG'
    scene.render.image_settings.color_mode = 'BW'
    scene.render.image_settings.color_depth = '8'
    scene.view_settings.view_transform = 'Raw'
    img.save_render(str(OUTPUT.with_name("SindenOcclusion.png")), scene=scene)
    bpy.data.objects.remove(target, do_unlink=True)
    for obj in objects:
        obj.hide_render = False
    scene.view_settings.view_transform = 'AgX'
    return starts, texcoords


# One draw call for the entire controller. Quantise positions to 0.01
# model units, use signed normalised normals, and share identical corners.
def export():
    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    objects = sorted(scene.objects, key=lambda o: (o["button"], o.name))
    starts, texcoords = bake(objects)
    tris, vertices, lookup = [], [], {}
    for obj in objects:
        mesh = obj.data
        mesh.calc_loop_triangles()
        normals = mesh.corner_normals
        local = {}
        for tri in mesh.loop_triangles:
            if tri.area < .000001:
                continue
            idx = []
            for l in tri.loops:
                if l not in local:
                    p = metal(mesh.vertices[mesh.loops[l].vertex_index].co)
                    n = metal(normals[l].vector)
                    point = tuple(round(q*100) for q in p)
                    normal = tuple(round(q*32767) for q in n)
                    v = (*point, *normal, obj["finish"], obj["button"], *texcoords[starts[obj.name] + l])
                    if v not in lookup:
                        lookup[v] = len(vertices)
                        vertices.append(v)
                    local[l] = lookup[v]
                idx.append(local[l])
            if len(set(idx)) == 3:
                tris.append(tuple(idx))

    print(f"{len(scene.objects)} objects, {len(vertices)} vertices, {len(tris)} triangles", flush=True)
    result = bytearray(struct.pack("<4sIII", b"LG3D", 2, len(vertices), len(tris)*3))
    for v in vertices:
        result.extend(struct.pack("<6h2B2x2H", *v))
    result.extend(b"".join(struct.pack("<III", *tri) for tri in tris))
    OUTPUT.write_bytes(result)
    print(f"Saved {len(result)} bytes to {OUTPUT}", flush=True)


export()
if "--blend" in sys.argv:
    # Optional editable Blender study. App builds use only the two exports.
    sys.path.insert(0, str(ROOT / "Model"))
    sys.dont_write_bytecode = True
    from studio import save_study
    save_study(scene, MATERIALS, ROOT / "build/Review/Sinden.blend")

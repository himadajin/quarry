"""Export a static plain-base or dressed Lily preview. Never save the .blend."""
import json
from pathlib import Path
import sys

import bpy

args = sys.argv[sys.argv.index("--") + 1:]
destination = Path(args[0]).resolve()
lily = "--lily" in args
if destination.suffix != ".glb":
    raise ValueError("Expected an output path ending in .glb")

context = bpy.context
objects = [o for o in context.scene.objects if o.type == "MESH" and o.visible_get()]
body = "03C  |  Body • dressed" if lily else "Body"
if not {body, "Head"}.issubset(o.name for o in objects):
    raise ValueError(f"Expected visible {body} and Head meshes")
if context.scene.unit_settings.scale_length != 1:
    raise ValueError("Expected one Blender unit per meter")
if lily:
    # Lily's line art uses inside-out hulls and backface culling. The static
    # preview draws both sides, so these hulls would occlude the real surfaces.
    for obj in objects:
        if "Outline" in obj.modifiers:
            obj.modifiers["Outline"].show_viewport = False
depsgraph = context.evaluated_depsgraph_get()

# Freeze the evaluated pose, including mirror, geometry nodes and subdivision.
# A fresh scene excludes hidden controls, parent rigs and animation tracks.
parts = {}
copies = []
for obj in objects:
    evaluated = obj.evaluated_get(depsgraph)
    mesh = bpy.data.meshes.new_from_object(evaluated, depsgraph=depsgraph)
    if not mesh.polygons:
        continue
    mesh.transform(evaluated.matrix_world)
    points = [(v.co.x, v.co.z, -v.co.y) for v in mesh.vertices]
    # Carry the evaluated point identity through glTF's UV/normal/material splits.
    # IDs are local to this node, never inferred from coincident positions.
    if len(points) > 2**24:
        raise ValueError("Point IDs must be exactly representable as Float32")
    identity = mesh.attributes.new("_QUARRY_VERTEX", "FLOAT", "POINT")
    identity.data.foreach_set("value", [float(i) for i in range(len(points))])
    used = {face.material_index for face in mesh.polygons}
    parts[obj.name] = dict(
        sourceVertices=len(obj.data.vertices),
        shapeKeys=len(obj.data.shape_keys.key_blocks) if obj.data.shape_keys else 0,
        vertexGroups=len(obj.vertex_groups),
        vertices=len(points),
        positions=points,
        triangles=len(mesh.loop_triangles),
        minimum=list(map(min, zip(*points))),
        maximum=list(map(max, zip(*points))),
        materials={
            mesh.materials[i].name: list(mesh.materials[i].diffuse_color[:3])
            for i in sorted(used)
        },
    )
    copies.append((obj, mesh))

scene = bpy.data.scenes.new("Quarry preview")
context.window.scene = scene
swatches = {}
for obj, mesh in copies:
    name = obj.name
    obj.name = "Original " + name
    mesh.name = name + " preview"
    scene.collection.objects.link(bpy.data.objects.new(name, mesh))
    # Use viewport swatches for procedural eye shaders as well as plain colors.
    for i, material in enumerate(mesh.materials):
        if material not in swatches:
            label = material.name
            material.name = "Original " + label
            swatch = bpy.data.materials.new(label)
            swatch.use_nodes = True
            shader = next(n for n in swatch.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
            shader.inputs["Base Color"].default_value = (*material.diffuse_color[:3], 1.0)
            swatches[material] = swatch
        mesh.materials[i] = swatches[material]

result = bpy.ops.export_scene.gltf(
    filepath=str(destination), export_format="GLB", use_active_scene=True,
    export_attributes=True, export_yup=True, export_animations=False, export_skins=False, export_morph=False,
    export_cameras=False, export_lights=False, export_normals=True,
)
if "FINISHED" not in result:
    raise RuntimeError("GLB export failed")
destination.with_suffix(".json").write_text(json.dumps(parts, separators=(",", ":")) + "\n")
print(len(parts), "parts,", sum(p["triangles"] for p in parts.values()), "triangles")

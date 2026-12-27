"""Run in background Blender with plain-base.blend open. Never save the .blend."""
import json
from pathlib import Path
import sys

import bpy

destination = Path(sys.argv[sys.argv.index("--") + 1]).resolve()
if destination.suffix != ".glb":
    raise ValueError("Expected an output path ending in .glb")

context = bpy.context
depsgraph = context.evaluated_depsgraph_get()
objects = [o for o in context.scene.objects if o.type == "MESH" and o.visible_get()]
if not {"Body", "Head"}.issubset(o.name for o in objects):
    raise ValueError("Expected visible Body and Head meshes")
if context.scene.unit_settings.scale_length != 1:
    raise ValueError("Expected one Blender unit per meter")

# Freeze the evaluated pose, including mirror, geometry nodes and subdivision.
# A fresh scene excludes hidden controls, parent rigs and animation tracks.
parts = {}
copies = []
for obj in objects:
    evaluated = obj.evaluated_get(depsgraph)
    mesh = bpy.data.meshes.new_from_object(evaluated, depsgraph=depsgraph)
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
for obj, mesh in copies:
    name = obj.name
    obj.name = "Original " + name
    mesh.name = name + " preview"
    scene.collection.objects.link(bpy.data.objects.new(name, mesh))
    # Use viewport swatches for procedural eye shaders as well as plain colors.
    for material in mesh.materials:
        tree = material.node_tree
        shader = next(n for n in tree.nodes if n.type == "BSDF_PRINCIPLED")
        color = shader.inputs["Base Color"]
        for link in list(color.links):
            tree.links.remove(link)
        color.default_value = material.diffuse_color

result = bpy.ops.export_scene.gltf(
    filepath=str(destination), export_format="GLB", use_active_scene=True,
    export_attributes=True, export_yup=True, export_animations=False, export_skins=False, export_morph=False,
    export_cameras=False, export_lights=False, export_normals=True,
)
if "FINISHED" not in result:
    raise RuntimeError("GLB export failed")
destination.with_suffix(".json").write_text(json.dumps(parts, separators=(",", ":")) + "\n")
print(len(parts), "parts,", sum(p["triangles"] for p in parts.values()), "triangles")

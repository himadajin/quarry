"""Export visible geometry from a Blender file without saving the scene."""

import argparse
import json
from pathlib import Path
import sys

import bpy


def preview_objects(context, options):
    if context.scene.unit_settings.scale_length != 1:
        raise ValueError("Expected one Blender unit per meter")
    objects = [o for o in context.scene.objects if o.type == "MESH" and o.visible_get()]
    dressed = options.profile == "lily"
    body = options.body or ("03C  |  Body • dressed" if dressed else "Body")
    missing = {body, options.head}.difference(o.name for o in objects)
    if missing:
        raise ValueError(f"Missing visible meshes: {sorted(missing)}")
    if dressed:
        # Inside-out outline hulls would occlude surfaces in a two-sided preview.
        for obj in objects:
            if "Outline" in obj.modifiers:
                obj.modifiers["Outline"].show_viewport = False
    return objects


def freeze(obj, depsgraph):
    evaluated = obj.evaluated_get(depsgraph)
    mesh = bpy.data.meshes.new_from_object(evaluated, depsgraph=depsgraph)
    if not mesh.polygons:
        return None
    mesh.transform(evaluated.matrix_world)
    if not mesh.materials or any(m is None for m in mesh.materials):
        raise ValueError(f"{obj.name}: assign a material and fill or remove empty slots")
    count = len(mesh.vertices)
    if count > 2**24:
        raise ValueError(f"{obj.name}: point IDs must be exactly representable as Float32")
    # UV, normal and material splits retain their original node-local point ID.
    identity = mesh.attributes.new("_QUARRY_VERTEX", "FLOAT", "POINT")
    identity.data.foreach_set("value", [float(i) for i in range(count)])
    return mesh


def reference_part(obj, mesh):
    # GLB only draws indexed triangles. Compact point IDs in the same order
    # as the importer, even when loose vertices leave gaps in the numbering.
    mesh.calc_loop_triangles()
    ids = sorted({i for triangle in mesh.loop_triangles for i in triangle.vertices})
    points = []
    for i in ids:
        x, y, z = mesh.vertices[i].co
        points.append((x, z, -y))
    used = {face.material_index for face in mesh.polygons}
    return dict(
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


def export_scene(context, copies, destination):
    # A fresh scene excludes controls, parent rigs and animation tracks.
    scene = bpy.data.scenes.new("Quarry preview")
    context.window.scene = scene
    swatches = {}
    for obj, mesh in copies:
        name = obj.name
        obj.name = "Original " + name
        mesh.name = name + " preview"
        scene.collection.objects.link(bpy.data.objects.new(name, mesh))
        # Viewport colors also work for procedural eye shaders.
        for i, material in enumerate(mesh.materials):
            if material not in swatches:
                label = material.name
                material.name = "Original " + label
                swatch = bpy.data.materials.new(label)
                if swatch.node_tree is None:
                    swatch.use_nodes = True
                shader = next(n for n in swatch.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
                shader.inputs["Base Color"].default_value = (*material.diffuse_color[:3], 1.0)
                swatches[material] = swatch
            mesh.materials[i] = swatches[material]

    result = bpy.ops.export_scene.gltf(
        filepath=str(destination), export_format="GLB", use_active_scene=True,
        export_attributes=True, export_yup=True, export_animations=False,
        export_skins=False, export_morph=False, export_cameras=False,
        export_lights=False, export_normals=True,
    )
    if "FINISHED" not in result:
        raise RuntimeError("GLB export failed")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("profile", choices=["plain", "lily"])
    parser.add_argument("destination", type=Path)
    parser.add_argument("--body", help="required visible body mesh")
    parser.add_argument("--head", default="Head", help="required visible head mesh")
    options = parser.parse_args(sys.argv[sys.argv.index("--") + 1:])
    destination = options.destination.resolve()
    if destination.suffix != ".glb":
        parser.error("Expected an output path ending in .glb")

    objects = preview_objects(bpy.context, options)
    depsgraph = bpy.context.evaluated_depsgraph_get()
    copies = []
    for obj in objects:
        mesh = freeze(obj, depsgraph)
        if mesh is not None:
            copies.append((obj, mesh))
    # Capture original names and colors before replacing materials.
    if options.profile == "plain":
        parts = {obj.name: reference_part(obj, mesh) for obj, mesh in copies}
    export_scene(bpy.context, copies, destination)
    if options.profile == "plain":
        destination.with_suffix(".json").write_text(
            json.dumps(parts, separators=(",", ":")) + "\n", encoding="utf-8"
        )
    print(len(copies), "parts,", sum(len(mesh.loop_triangles) for _, mesh in copies), "triangles")


if __name__ == "__main__":
    main()

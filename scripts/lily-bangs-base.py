"""Hide the old bangs in a copy of the static, flat Lily GLB preview."""
import json
from pathlib import Path
import struct
import sys


def without_bangs(glb):
    if len(glb) < 20:
        raise ValueError("Incomplete Lily GLB header")
    magic, version, length, size, kind = struct.unpack_from("<4sIII4s", glb)
    if (magic, version, length, kind) != (b"glTF", 2, len(glb), b"JSON"):
        raise ValueError("Expected the GLB 2.0 preview from make lily")
    doc = json.loads(glb[20:20 + size])
    nodes = doc["nodes"]
    scene = doc["scenes"][doc.get("scene", 0)]
    roots = scene["nodes"]
    names = [nodes[i].get("name") for i in roots]
    omit = {"Hair  |  Fringe", "Hair  |  Temple locks"}
    if any(names.count(name) != 1 for name in omit | {"Head"}) or any(
        nodes[i].get("children") for i in roots
    ):
        raise ValueError("Expected Lily's flat scene with one head, fringe and temple locks")

    # Only scene membership changes. Keep every mesh and the BIN chunk intact.
    scene["nodes"] = [i for i in roots if nodes[i].get("name") not in omit]
    data = json.dumps(doc, ensure_ascii=False, separators=(",", ":")).encode()
    data += b" " * (-len(data) % 4)
    header = struct.pack("<4sIII4s", magic, version, length - size + len(data), len(data), kind)
    return header + data + glb[20 + size:]


if __name__ == "__main__":
    source, destination = map(Path, sys.argv[1:])
    if destination.exists() and source.samefile(destination):
        raise ValueError("Output must be separate from the original Lily preview")
    destination.write_bytes(without_bangs(source.read_bytes()))

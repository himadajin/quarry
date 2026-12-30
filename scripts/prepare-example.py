"""Prepare a working copy or a generated view of a bundled Quarry example."""

import argparse
from pathlib import Path
import sys


def replace_once(source, old, new):
    count = source.count(old)
    if count != 1:
        raise ValueError(f"Expected one occurrence of {old!r}, found {count}")
    # The bundled declarations and mesh calls start on their own lines.
    # Reject stale matches inside a comment or a different expression.
    before, _, after = source.partition(old)
    line_start = before.rfind("\n") + 1
    if before[line_start:].strip():
        raise ValueError(f"Expected {old!r} at the start of a code line")
    if not new and after.startswith("\n"):
        return before[:line_start] + after[1:]
    return before + new + after


def prepare(source, mode):
    if mode == "dressed":
        return replace_once(
            source, 'load_mesh("../local/plain-base.glb")', 'load_mesh("../local/lily.glb")'
        )
    if mode == "overlay":
        source = replace_once(source, "fn main(", "fn isolated(")
        return replace_once(source, "fn on_lily(", "fn main(")
    if mode == "bangs-only":
        base = 'load_mesh("../local/lily-bangs-base.glb").rotate_y(turn),'
        return replace_once(source, base, "")
    raise ValueError(f"Unknown example mode: {mode}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=["dressed", "overlay", "bangs-only"])
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", nargs="?", type=Path, help="omit to print the new template")
    args = parser.parse_args()
    try:
        result = prepare(args.source.read_text(encoding="utf-8"), args.mode)
        if args.destination is None:
            sys.stdout.write(result)
            return
        if args.destination.exists() and args.destination.samefile(args.source):
            raise ValueError("Destination must differ from the example source")
        # Only the disposable isolated view can be regenerated in place.
        mode = "w" if args.mode == "bangs-only" else "x"
        with args.destination.open(mode, encoding="utf-8") as output:
            output.write(result)
    except (OSError, ValueError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()

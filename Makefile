.PHONY: build core test view render

MODEL ?= examples/cube.qr
PNG ?= output/cube.png
CONFIG ?= release

build: core
	swift build -c $(CONFIG) --product quarry

core:
	cargo build --locked --release --target-dir target -p quarry-ffi

test: core
	cargo test --locked --workspace
	swift test

view: build
	.build/$(CONFIG)/quarry view "$(MODEL)"

render: build
	mkdir -p "$$(dirname "$(PNG)")"
	.build/$(CONFIG)/quarry render "$(MODEL)" --output "$(PNG)"

.PHONY: app
CONTENTS := .build/Quarry.app/Contents

app: build
	mkdir -p $(CONTENTS)/MacOS $(CONTENTS)/Resources
	cp macOS/Info.plist $(CONTENTS)/Info.plist
	cp .build/$(CONFIG)/quarry $(CONTENTS)/MacOS/quarry.new
	mv $(CONTENTS)/MacOS/quarry.new $(CONTENTS)/MacOS/quarry
	ditto .build/$(CONFIG)/Quarry_QuarryMetal.bundle $(CONTENTS)/Resources/Quarry_QuarryMetal.bundle
	codesign --force --sign - .build/Quarry.app

.PHONY: test-live
test-live: build
	swift scripts/verify-session.swift .build/$(CONFIG)/quarry

.PHONY: plain-base
BLENDER ?= /Applications/Blender.app/Contents/MacOS/Blender
plain-base: local/plain-base.glb

local/plain-base.glb: local/plain-base.blend scripts/export-plain-base.py
	"$(BLENDER)" -b --factory-startup --disable-autoexec "$<" --python-exit-code 1 --python scripts/export-plain-base.py -- "$@"

.PHONY: face
face: build plain-base
	.build/$(CONFIG)/quarry view examples/plain-face.qr --frame-mm 0,1415,0,258

.PHONY: reference lily
reference: build plain-base
	.build/$(CONFIG)/quarry view examples/lily-reference.qr

local/lily.glb: local/lily.blend scripts/export-plain-base.py
	"$(BLENDER)" -b --factory-startup --disable-autoexec "$<" --python-exit-code 1 --python scripts/export-plain-base.py -- "$@" --lily

# Seed the local document once. Never overwrite subsequent modeling edits.
local/lily-reference.qr:
	sed 's|plain-base.glb|lily.glb|' examples/lily-reference.qr > "$@"

lily: build local/lily.glb local/lily-reference.qr
	.build/$(CONFIG)/quarry view local/lily-reference.qr

.PHONY: fringe fringe-lily
fringe: build
	.build/$(CONFIG)/quarry view examples/lily-fringe.qr --reference front --frame-mm 0,1460,0,350 --contour --opacity 0.55

local/lily-fringe.qr:
	sed -e 's/^fn main(/fn isolated(/' -e 's/^fn on_lily(/fn main(/' examples/lily-fringe.qr > "$@"

fringe-lily: build local/lily.glb local/lily-fringe.qr
	.build/$(CONFIG)/quarry view local/lily-fringe.qr --reference front --frame-mm 0,1460,0,350 --opacity 0

.PHONY: variants
variants: build
	.build/$(CONFIG)/quarry variants examples/lily-fringe.qr --param tipDepth --values -10mm,0mm,+10mm \
		--reference front,left --frame-mm -18,1477,62,242 --width 768 --height 768 \
		--contour --opacity 0.55 --output output/lily-variants

.PHONY: bangs bangs-only
local/lily-bangs-base.glb: local/lily.glb scripts/lily-bangs-base.py
	python3 scripts/lily-bangs-base.py "$<" "$@"

bangs: build local/lily-bangs-base.glb
	.build/$(CONFIG)/quarry view examples/lily-bangs.qr --reference front --frame-mm 0,1440,15,355 --opacity 0

# Keep a single editable source. This generated view needs just the three plates.
output/lily-bangs-only.qr: examples/lily-bangs.qr
	mkdir -p output
	grep -Fv 'load_mesh("../local/lily-bangs-base.glb")' "$<" > "$@"

bangs-only: build output/lily-bangs-only.qr
	.build/$(CONFIG)/quarry view output/lily-bangs-only.qr --reference front --frame-mm 0,1465,60,280 --contour --opacity 0.65

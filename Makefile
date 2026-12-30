.PHONY: build core test view render help test-examples scout-reference scout-variants

MODEL ?= examples/cube.qr
PNG ?= output/cube.png
CONFIG ?= release

build: core
	swift build -c $(CONFIG) --product quarry

help:
	@echo 'make view [MODEL=examples/cube.qr]                 Open a model'
	@echo 'make render [MODEL=examples/cube.qr] [PNG=output/cube.png]'
	@echo 'make scout-reference | scout-variants              Bundled Scout examples'
	@echo 'make test | test-live | test-examples              Unit, live viewer or example tools'
	@echo 'Optional examples (see docs/examples for exact names and setup):'
	@echo '  plain-base | face                               plain-base.blend'
	@echo '  lily-reference (reference)                      plain-base.blend + 4 PNGs'
	@echo '  lily                                            lily.blend + 4 PNGs'
	@echo '  lily-fringe (fringe) | lily-variants (variants)  3 PNGs'
	@echo '  lily-bangs-only (bangs-only)                     3 PNGs'
	@echo '  lily-overlay (fringe-lily) | lily-bangs (bangs)  lily.blend + 3 PNGs'
	@echo 'MODEL applies to view/render only. PNG applies to render only.'

scout-reference: build
	.build/$(CONFIG)/quarry view examples/reference.qr

scout-variants: build
	.build/$(CONFIG)/quarry variants examples/scout.qr --standalone --param eyeGap --values 8,12,16 \
		--camera front,right --frame-mm 0,81,0,104 --width 512 --height 512 --output output/scout-views

test-examples:
	python3 scripts/test-examples.py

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

.PHONY: plain-base face lily lily-reference lily-fringe lily-overlay lily-variants lily-bangs lily-bangs-only
BLENDER ?= /Applications/Blender.app/Contents/MacOS/Blender
EXPORT = "$(BLENDER)" -b --factory-startup --disable-autoexec "$<" --python-exit-code 1 --python scripts/export-preview.py --

# One shared check even for parallel requests on macOS Make 3.81.
local/plain-base.glb local/plain-base.json: plain-base
plain-base: local/plain-base.blend scripts/export-preview.py
	@for input in $^; do \
		if [ ! -f local/plain-base.glb ] || [ ! -f local/plain-base.json ] || \
			[ "$$input" -nt local/plain-base.glb ] || [ "$$input" -nt local/plain-base.json ]; then \
			$(EXPORT) plain local/plain-base.glb || exit 1; \
			break; \
		fi; \
	done

face: build plain-base
	.build/$(CONFIG)/quarry view examples/plain-face.qr --frame-mm 0,1415,0,258

lily-reference: build plain-base
	.build/$(CONFIG)/quarry view examples/lily-reference.qr

local/lily.glb: local/lily.blend scripts/export-preview.py
	$(EXPORT) lily "$@"

# Seed local documents once. Later edits belong to the modeler.
local/lily-reference.qr:
	python3 scripts/prepare-example.py dressed examples/lily-reference.qr "$@"

lily: build local/lily.glb local/lily-reference.qr
	.build/$(CONFIG)/quarry view local/lily-reference.qr

lily-fringe: build
	.build/$(CONFIG)/quarry view examples/lily-fringe.qr --reference front --frame-mm 0,1460,0,350 --contour --opacity 0.55

local/lily-fringe.qr:
	python3 scripts/prepare-example.py overlay examples/lily-fringe.qr "$@"

lily-overlay: build local/lily.glb local/lily-fringe.qr
	.build/$(CONFIG)/quarry view local/lily-fringe.qr --reference front --frame-mm 0,1460,0,350 --opacity 0

lily-variants: build
	.build/$(CONFIG)/quarry variants examples/lily-fringe.qr --param tipDepth --values -10mm,0mm,+10mm \
		--reference front,left --frame-mm -18,1477,62,242 --width 768 --height 768 \
		--contour --opacity 0.55 --output output/lily-variants

local/lily-bangs-base.glb: local/lily.glb scripts/lily-bangs-base.py
	python3 scripts/lily-bangs-base.py "$<" "$@"

lily-bangs: build local/lily-bangs-base.glb
	.build/$(CONFIG)/quarry view examples/lily-bangs.qr --reference front --frame-mm 0,1440,15,355 --opacity 0

output/lily-bangs-only.qr: examples/lily-bangs.qr scripts/prepare-example.py
	mkdir -p output
	python3 scripts/prepare-example.py bangs-only "$<" "$@"

lily-bangs-only: build output/lily-bangs-only.qr
	.build/$(CONFIG)/quarry view output/lily-bangs-only.qr --reference front --frame-mm 0,1465,60,280 --contour --opacity 0.65

.PHONY: reference fringe fringe-lily variants bangs bangs-only
reference: lily-reference
fringe: lily-fringe
fringe-lily: lily-overlay
variants: lily-variants
bangs: lily-bangs
bangs-only: lily-bangs-only

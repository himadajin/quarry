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
	cp .build/$(CONFIG)/quarry $(CONTENTS)/MacOS/quarry
	ditto .build/$(CONFIG)/Quarry_QuarryMetal.bundle $(CONTENTS)/Resources/Quarry_QuarryMetal.bundle
	codesign --force --sign - .build/Quarry.app

.PHONY: test-live
test-live: build
	swift scripts/verify-session.swift .build/$(CONFIG)/quarry

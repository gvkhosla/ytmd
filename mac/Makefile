# ytmd — a native macOS app for the ytmd library.
#
#   make            build the engine and the app bundle
#   make test       Rust unit tests, offline Swift Inbox checks and Swift integration checks
#   make parity     compare the Rust engine against the Python CLI on your library
#   make run        launch the built app
#   make clean

ROOT := $(shell pwd)
CLI ?= ytmd

.PHONY: all core app bundle test integration parity run icon clean

all: bundle

core:
	cd ../core && cargo build --release

app: core
	cd app && swift build -c release

bundle:
	sh scripts/build_app.sh

icon:
	rm -f app/Resources/AppIcon.icns
	sh scripts/build_app.sh

test: core
	cd ../core && cargo test --release
	@dir=$$(mktemp -d); trap 'rm -rf "$$dir"' EXIT; \
	  swiftc -o "$$dir/inbox-checks" app/Sources/Ytmd/InboxFeed.swift tests/inbox.swift && "$$dir/inbox-checks"
	swift run --package-path app YtmdIntegrationChecks

integration:
	swift run --package-path app YtmdIntegrationChecks

parity: core
	python3 tests/parity.py --cli $(CLI)

run: bundle
	open dist/ytmd.app

clean:
	cd ../core && cargo clean
	cd app && swift package clean
	rm -rf dist

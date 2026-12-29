SHELL := /bin/bash
APP := build/BarMix.app
BIN := $(APP)/Contents/MacOS/BarMix
LIB := target/release/libbarmix.a
CORE := mac/Hardware.swift mac/Route.swift
SWIFT := swiftc -target $(shell uname -m)-apple-macos14.2 -module-cache-path build/modules -import-objc-header mac/Mixer.h -parse-as-library -warnings-as-errors -O

.PHONY: all test check run probe
all: $(BIN)

$(LIB): Cargo.toml Cargo.lock src/lib.rs
	cargo build --offline --locked --release

$(BIN): $(LIB) mac/*.swift mac/Mixer.h mac/Info.plist
	mkdir -p $(dir $@)
	cp mac/Info.plist $(APP)/Contents/Info.plist
	$(SWIFT) mac/*.swift $(LIB) -o $@
	codesign --force --sign - $(APP)
	codesign --verify --strict $(APP)

build/probe: $(CORE) tests/Probe.swift mac/Mixer.h $(LIB)
	mkdir -p build
	$(SWIFT) $(CORE) tests/Probe.swift $(LIB) -o $@

probe: build/probe
	./build/probe

test: $(LIB)
	cargo fmt --check
	cargo clippy --offline --all-targets -- -D warnings
	cargo test --offline
	mkdir -p build
	$(SWIFT) $(CORE) mac/Mixer.swift tests/Checks.swift $(LIB) -o build/checks
	./build/checks
	suite=local.barmix.test.$$(uuidgen); ./build/checks save $$suite && ./build/checks restore $$suite && ./build/checks cleared $$suite

check: test all

run: all
	open $(APP)

.PHONY: live-check
live-check: all
	open -n -W --stdout "$(CURDIR)/build/live.log" --stderr "$(CURDIR)/build/live.err" $(APP) --args --live-check
	cat build/live.log
	grep -qx PASS build/live.log

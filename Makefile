# Weft: build, test and package with Command Line Tools only.
DEVDIR  := $(shell xcode-select -p)
PLUGINS := $(DEVDIR)/usr/lib/swift/host/plugins/testing
# Plain `swift test` on Command Line Tools fails about half the time with
# "plugin for module 'TestingMacros' not found"; an explicit plugin path fixes it.
TESTFLAGS := $(if $(findstring CommandLineTools,$(DEVDIR)),-Xswiftc -plugin-path -Xswiftc $(PLUGINS))
FORMAT_PATHS := Package.swift Sources Tests

build:
	swift build

test:
	swift test $(TESTFLAGS)

lint:
	swift format lint --strict --recursive $(FORMAT_PATHS)

fmt:
	swift format format --in-place --recursive $(FORMAT_PATHS)

arch:
	scripts/check-arch.sh

check: build lint arch test

app:
	scripts/bundle.sh

install: app
	mkdir -p $(HOME)/Applications
	rm -rf $(HOME)/Applications/Weft.app
	cp -R build/Weft.app $(HOME)/Applications/

clean:
	rm -rf .build build

.PHONY: build test lint fmt arch check app install clean

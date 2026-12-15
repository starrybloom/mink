CARGO ?= cargo
SWIFT ?= swift
DESKTOP_DIR := src/desktop

.PHONY: all backend desktop test test-rust test-swift run clean

all: backend desktop

# Builds libmink_backend.a (staticlib) + libmink_backend.dylib (cdylib) into target/release.
backend:
	$(CARGO) build --release --workspace --lib

desktop: backend
	cd $(DESKTOP_DIR) && $(SWIFT) build

test-rust:
	$(CARGO) test --workspace

test-swift: backend
	cd $(DESKTOP_DIR) && $(SWIFT) test

test: test-rust test-swift

run: backend
	cd $(DESKTOP_DIR) && $(SWIFT) run Mink

clean:
	$(CARGO) clean
	cd $(DESKTOP_DIR) && $(SWIFT) package clean

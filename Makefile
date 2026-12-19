ZIG ?= zig
XSH ?= xsh
ZIG_FLAGS ?= -Doptimize=ReleaseSafe
OUT_DIR ?= $(CURDIR)/.work/tmp/fx-release

.PHONY: build test lint clean release
build:
	$(ZIG) build $(ZIG_FLAGS)

test:
	$(ZIG) build test $(ZIG_FLAGS) --summary all --test-timeout 300s

lint:
	$(ZIG) build test-compile $(ZIG_FLAGS) --summary all

clean:
	rm -rf .zig-cache zig-out

release:
	$(XSH) scripts/release-bootstrap.xsh -- "$(CURDIR)" "$(OUT_DIR)" "$$(command -v "$(XSH)")"

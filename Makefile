ZIG ?= zig
ZIG_FLAGS ?= -Doptimize=ReleaseSafe

.PHONY: build test lint clean
build:
	$(ZIG) build $(ZIG_FLAGS)

test:
	$(ZIG) build test $(ZIG_FLAGS) --summary all --test-timeout 300s

lint:
	$(ZIG) build test-compile $(ZIG_FLAGS) --summary all

clean:
	rm -rf .zig-cache zig-out

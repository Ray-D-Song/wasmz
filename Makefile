BIN      := wasmz
INSTALL  := $(HOME)/.local/bin

.PHONY: build-debug build release install install-debug install-release uninstall test test-sqlite clib deps bench count-ops build-wasi build-wasm

build-debug:
	zig build -Doptimize=debug -Dprofiling=true
	@ls -lh zig-out/bin/$(BIN)

build:
	zig build -Doptimize=safe -Dprofiling=true
	@ls -lh zig-out/bin/$(BIN)

release:
	zig build -Doptimize=fast
	@ls -lh zig-out/bin/$(BIN)

install-debug: build-debug
	mkdir -p $(INSTALL)
	cp zig-out/bin/$(BIN) $(INSTALL)/$(BIN)
	@echo "Installed $(INSTALL)/$(BIN)"

install: build
	mkdir -p $(INSTALL)
	cp zig-out/bin/$(BIN) $(INSTALL)/$(BIN)
	@echo "Installed $(INSTALL)/$(BIN)"

install-release: release
	mkdir -p $(INSTALL)
	cp zig-out/bin/$(BIN) $(INSTALL)/$(BIN)
	@echo "Installed $(INSTALL)/$(BIN)"

uninstall:
	rm -f $(INSTALL)/$(BIN)
	@echo "Removed $(INSTALL)/$(BIN)"

test:
	zig build test
	@echo "All unit tests passed."

test-sqlite:
	zig build test-sqlite -Doptimize=fast

clib:
	zig build clib
	@ls -lh zig-out/lib/libwasmz.* 2>/dev/null || ls -lh zig-out/lib/
	@ls -lh zig-out/include/wasmz.h

deps:
	./bench/deps.sh

bench: deps
	./bench/bench.sh

count-ops:
	$(MAKE) install-debug
	./tests/profiling-qjs-fib.sh

build-wasi:
	zig build wasi
	@ls -lh zig-out/wasi/wasmz.wasm

build-wasm:
	zig build wasm
	@ls -lh zig-out/wasm/wasmz.wasm

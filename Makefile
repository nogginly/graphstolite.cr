# Makefile for Graphstolite

BUILD_FLAGS ?=
SHARDS ?= shards
CRYSTAL ?= crystal
environment ?= dev

.DEFAULT_GOAL := help

.PHONY: help deplibs deps test lint format docs build-samples run-samples clean wipe run

# Show available targets (mirrors `ops` action list)
help:
	@echo "Available targets:"
	@echo "  help                   Show this help message"
	@echo "  deps                   Bootstrap dependencies (shards + ameba)"
	@echo "  test                   Run all tests"
	@echo "  lint                   Run Crystal source linter (ameba)"
	@echo "  format                 Format Crystal sources"
	@echo "  docs                   Generate API docs in docs/ (not committed)"
	@echo "  build-samples          Build samples/*.cr into bin/samples/"
	@echo "  run-samples            Build, then run every sample"
	@echo "  clean                  Clear prior builds"
	@echo "  wipe                   Clear build caches and prior builds"
	@echo "  run                    Compile and run the source file"

# Support loading encrypted environment vars using `ejson` for commands
# that need API keys
define load_secrets
	if [ -f "config/$(environment)/secrets.ejson" ]; then \
		eval "$$(ejson d config/$(environment)/secrets.ejson | jq -r '.environment | to_entries[] | "export \(.key)=\(.value | @sh)"')"; \
		fi
endef

deplibs:
	$(SHARDS) check || $(SHARDS) install

bin:
	mkdir -p bin

SAMPLES := $(patsubst samples/%.cr,bin/samples/%,$(wildcard samples/*.cr))

bin/ameba: bin deplibs
	$(CRYSTAL) build -o bin/ameba lib/ameba/bin/ameba.cr

# Bootstrap dependencies (ops custom deps; useful where `ops` is unavailable)
deps: bin/ameba

# Run all tests
test:
	$(CRYSTAL) spec -Dtest $(ARGS)

# Run Crystal source linter (ameba)
lint:
	bin/ameba src/ spec/ samples/ $(ARGS)

# Format Crystal sources
format:
	$(CRYSTAL) tool format src/ spec/ samples/ $(ARGS)

# Generate API docs in docs/, which is git-ignored
docs:
	$(CRYSTAL) docs -o docs src/graphstolite.cr $(ARGS)

# Build each sample; rebuilt when it or the library changes
bin/samples/%: samples/%.cr $(wildcard src/*.cr src/*/*.cr src/*/*/*.yml) | deplibs
	@mkdir -p bin/samples
	$(CRYSTAL) build $(BUILD_FLAGS) -o $@ $<

build-samples: $(SAMPLES)

# Run every sample, stopping at the first that fails
run-samples: build-samples
	@set -e; for sample in $(SAMPLES); do echo "== $$sample"; $$sample; done

# Clear prior builds
clean:
	rm -rf bin

# Clear build caches and prior builds
wipe: clean
	$(CRYSTAL) clear_cache

# ops.yml
run: deplibs
	@$(load_secrets); crystal run $(ARGS)

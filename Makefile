# Makefile for Graphstolite

BUILD_FLAGS ?=
SHARDS ?= shards
CRYSTAL ?= crystal
environment ?= dev

.DEFAULT_GOAL := help

.PHONY: help deplibs deps test lint format docs clean wipe run

# Show available targets (mirrors `ops` action list)
help:
	@echo "Available targets:"
	@echo "  help                   Show this help message"
	@echo "  deps                   Bootstrap dependencies (shards + ameba)"
	@echo "  test                   Run all tests"
	@echo "  lint                   Run Crystal source linter (ameba)"
	@echo "  format                 Format Crystal sources"
	@echo "  docs                   Generate API docs in docs/ (not committed)"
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

bin/ameba: bin deplibs
	$(CRYSTAL) build -o bin/ameba lib/ameba/bin/ameba.cr

# Bootstrap dependencies (ops custom deps; useful where `ops` is unavailable)
deps: bin/ameba

# Run all tests
test:
	$(CRYSTAL) spec -Dtest $(ARGS)

# Run Crystal source linter (ameba)
lint:
	bin/ameba src/ spec/ $(ARGS)

# Format Crystal sources
format:
	$(CRYSTAL) tool format src/ spec/ $(ARGS)

# Generate API docs in docs/, which is git-ignored
docs:
	$(CRYSTAL) docs -o docs src/graphstolite.cr $(ARGS)

# Clear prior builds
clean:
	rm -rf bin

# Clear build caches and prior builds
wipe: clean
	$(CRYSTAL) clear_cache

# ops.yml
run: deplibs
	@$(load_secrets); crystal run $(ARGS)

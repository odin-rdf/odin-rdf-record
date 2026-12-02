# Odin source collections. The parser is a sibling checkout rather than a
# vendored copy, so it is reached through a collection instead of a relative
# path -- `import "rdf:rdf"` for the data model and the format packages.
# ols.json declares the same collection so the language server resolves what
# the compiler does.
COLL := -collection:rdf=../odin-rdf-parser

# Every package with tests. record/ingest is the opt-in subpackage that
# turns parsed documents into ops (RECORD-I-0003 decision 7); tests/ingest
# sweeps it over the parser repo's vendored W3C suites, reached through the
# sibling checkout, and drives the dump round trip, so it needs the built
# binary and the test target depends on tool. tests/readme compiles the
# README's example. tests/ingest runs the Python verifier
# (tests/verify/rdflog_verify.py), so the test target requires python3 and
# says so rather than failing cryptically.
#
# The proof, tool and scale suites used to live here as separate packages.
# They are `record/{proof,tool,scale}_test.odin` now, IN the package
# (RECORD-T-0034): Odin scopes @(private) to the package, so a suite outside
# it forced 43 internal names to stay exported and put them in every
# consumer's completion list. tests/ingest and tests/readme cannot follow --
# they import record/ingest, which imports record, and in-package that is a
# cycle -- but neither holds an internal name.
#
# The scale measurement keeps its own pass below. Its @(test) procedures are
# behind `when #config(RECORD_SCALE, false)` so the ordinary run does not
# execute a wall-clock budget in a debug build; only the tests are guarded,
# not the helpers, because an unused import is an error in Odin and an unused
# procedure is not.
# record/ingest has no tests of its own: tests/ingest tests it, and `make
# check` vets it. From Odin dev-2026-12 `odin test` refuses a package with no
# @(test) procedure, so it is not listed here.
PKGS := record tests/ingest tests/readme

# There is no Term_ID width matrix here, deliberately. The family's dual-width
# convention exists because odin-rdf-store makes ID width a build-time choice
# (STORE-A-0001). This store fixes both of its widths by design -- u64 term IDs
# on disk (doc/design/api.md par. 3.5), u32 resident with an inline range
# (par. 3) -- because the inline encoding is frozen at first write (par. 3.3)
# and a build knob would put that freeze at the mercy of a flag.

.PHONY: all help test check api tool install clean

all: test

# The description of a target is the `##` on its own recipe line, which is what
# help greps for -- prose above a target is for a reader of this file, not the
# listing. A target with no `##` is internal and stays out of it.
help: ## Show available targets
	@awk 'BEGIN {FS = ":.*## "}; /^[a-zA-Z0-9_.-]+:.*## / {printf "%-16s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

# The test runner tracks allocations per test but only warns about leaks and bad
# frees by default, which a passing build hides. Promote them to failures.
TEST_FLAGS := -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true $(COLL)

test: tool ## Run the test suite
	@command -v python3 >/dev/null 2>&1 || \
		{ echo "error: python3 is required — the cross-implementation suite runs tests/verify/rdflog_verify.py"; exit 1; }
	@for pkg in $(PKGS); do \
		echo "-- $$pkg --"; \
		odin test $$pkg $(TEST_FLAGS) || exit 1; \
	done
	@echo "-- record scale measurement (optimized) --"
	@odin test record $(TEST_FLAGS) -define:RECORD_SCALE=true -o:speed

check: ## Vet every package, then check the public surface
	@for pkg in $(PKGS); do \
		echo "-- $$pkg --"; \
		odin check $$pkg -no-entry-point -vet -strict-style $(COLL) || exit 1; \
	done
	@echo "-- record (RECORD_SCALE) --"
	@odin check record -no-entry-point -vet -strict-style $(COLL) -define:RECORD_SCALE=true
	@echo "-- tool --"
	@odin check tool -vet -strict-style $(COLL)
	@$(MAKE) --no-print-directory api

# What this package exports is a decision, not a residue (RECORD-I-0005).
# doc/api-surface.txt states it; this target holds it. `odin doc` is the input
# because it is the compiler's own view of what is reachable -- a name that
# stops being @(private) shows up here whether or not anything uses it yet.
# Runs as part of `check`, so CI carries it on every runner.
api: ## Check the exported surface against doc/api-surface.txt
	@echo "-- api surface --"
	@command -v python3 >/dev/null 2>&1 || \
		{ echo "error: python3 is required — the surface check runs tests/api/api_surface.py"; exit 1; }
	@python3 tests/api/api_surface.py check

# The CLI (log.md par. 12 q6): verify, dump, head — the auditor's read
# surface, a consumer of the record package like any other. The binary is
# `rdfrecord` rather than `record`: installed, it sits on PATH beside a
# consumer's own rdf-prefixed tools (a generator, a checker, a formatter, a
# seeder), and `record` is a word too common to own there. record/tool_test.odin locates it by #directory.
BIN := build/rdfrecord

tool: ## Build the record CLI into build/rdfrecord
	@mkdir -p build
	odin build tool -out:$(BIN) -vet -strict-style $(COLL)

# What `install` places is one optimized binary — this repository is a library
# and the CLI is its only executable. The debug build `tool` makes is the one
# the test suite drives; an installed tool is somebody's auditor, so it is
# built -o:speed into its own path and never overwrites build/rdfrecord.
# INSTALL_DIR is the one knob, defaulting to the per-user bin directory the
# XDG layout puts on PATH, the usual per-user install target; a system
# install is `make install INSTALL_DIR=/usr/local/bin` under whatever
# privilege that needs. `install -m 0755` rather than `cp` so a running
# binary is replaced rather than written through, and so the mode is stated
# rather than inherited from build/'s umask.
INSTALL_DIR ?= $(HOME)/.local/bin
RELEASE_BIN := build/rdfrecord-release

install: ## Build an optimized rdfrecord and install it into INSTALL_DIR
	@mkdir -p build
	odin build tool -out:$(RELEASE_BIN) -o:speed -vet -strict-style $(COLL)
	@install -d $(INSTALL_DIR)
	@install -m 0755 $(RELEASE_BIN) $(INSTALL_DIR)/rdfrecord
	@echo "install: $(INSTALL_DIR)/rdfrecord"

clean: ## Remove build/
	rm -rf build

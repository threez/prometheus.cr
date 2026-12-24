.PHONY: fmt fmtcheck fix lint spec docs clean version tag coverage bench

all: clean fmt fix docs spec

# Line coverage via kcov (Linux/macOS); fails below COVERAGE_MIN percent.
COVERAGE_MIN ?= 90
coverage:
	mkdir -p bin
	crystal build spec/all_spec.cr -o bin/spec --debug
	kcov --include-path=$(PWD)/src coverage bin/spec
	@f=$$(find coverage -name coverage.json | grep -v merged | head -1); \
	pct=$$(grep '"file":' $$f | sed 's/.*"covered_lines": *"\([0-9]*\)".*"total_lines": *"\([0-9]*\)".*/\1 \2/' | awk '{c+=$$1; t+=$$2} END{printf "%.2f", t ? 100*c/t : 0}'); \
	echo "report: $$f"; echo "coverage: $$pct%"; \
	awk -v p="$$pct" -v m="$(COVERAGE_MIN)" 'BEGIN{exit !(p+0 >= m+0)}'

bench:
	crystal run --release examples/bench.cr

fmt:
	crystal tool format

fmtcheck:
	crystal tool format --check

spec:
	crystal spec -v

AMEBA=./lib/ameba/bin/ameba

$(AMEBA): $(AMEBA).cr
	crystal build -o $@ $(AMEBA).cr

fix:
	$(AMEBA) --fix

lint: $(AMEBA)
	$(AMEBA)

docs:
	crystal docs

clean:
	rm -rf bin
	rm -rf docs

# Sync the VERSION constant in src/ to match shard.yml's version field.
# Bump shard.yml's version first, then run `make version`.
version:
	@V=$$(grep '^version:' shard.yml | sed -E 's/^version:[[:space:]]*//'); \
	for f in $$(grep -rl '^[[:space:]]*VERSION[[:space:]]*=[[:space:]]*"[^"]*"' src/ 2>/dev/null); do \
		sed -E "s/^([[:space:]]*VERSION[[:space:]]*=[[:space:]]*)\"[^\"]*\"/\\1\"$$V\"/" "$$f" > "$$f.tmp" && mv "$$f.tmp" "$$f"; \
		echo "updated $$f to $$V"; \
	done

# Create an annotated git tag "vX.Y.Z" from shard.yml's version field.
tag:
	@V=$$(grep '^version:' shard.yml | sed -E 's/^version:[[:space:]]*//'); \
	git tag -a "v$$V" -m "Release v$$V"; \
	echo "tagged v$$V"

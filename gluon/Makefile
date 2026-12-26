.PHONY: lint clean test test-ci coverage bench bench-check bench-list

XSH ?= xsh
XSHT ?= xsht

lint:
	CARGO_BUILD_WARNINGS=deny cargo check --workspace --all-targets

test: test-ci

test-ci:
	$(XSHT) test tests/benchmarks
	bash tests/differential/test-references.sh
	bash tests/differential/test-symbols.sh
	bash tests/differential/test-ninja-observables.sh
	cargo test --profile dist --locked

coverage:
	cargo llvm-cov --workspace --locked --branch --summary-only

clean:
	cargo clean

bench:
	$(XSH) tests/benchmarks/driver.xsh -- run $(BENCH_ARGS)

bench-check:
	$(XSH) tests/benchmarks/driver.xsh -- check $(BENCH_ARGS)

bench-list:
	$(XSH) tests/benchmarks/driver.xsh -- list

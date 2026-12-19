# Single entry point for the Laputa monorepo.
#
# XSH is co-developed in its own checkout at XSH_ROOT. Host tools default to
# its release binaries; PM loads PKGBUILD modules and spawns XSH runners at
# runtime, and those resolve `pm.*` imports only through XSH_MODULE_PATH,
# which xsht-config.ini cannot provide.
#
# A Linux host needs no Rust toolchain: when XSH_ROOT has no release build,
# the host tools are the static musl binaries `make host-xsh` builds in XSH's
# own `xsh-test` image under .out/host/<host arch>/, and `make mirror` runs a
# mirror built the same way.

XSH_ROOT ?= ../xsh
XSH_ROOT_ABS := $(abspath $(XSH_ROOT))
ASTERINAS_LOCAL ?= 0
export ASTERINAS_LOCAL

# The machine running make. Docker images and host tools follow it, and ARCH
# (the seed and package target) defaults to it: aarch64 on Apple Silicon and
# arm64 Linux, x86_64 on an amd64 Linux host.
HOST_OS := $(shell uname -s)
HOST_ARCH := $(patsubst arm64,aarch64,$(patsubst amd64,x86_64,$(shell uname -m)))
HOST_TRIPLE := $(HOST_ARCH)-unknown-linux-musl
HOST_DOCKER_PLATFORM := linux/$(if $(filter x86_64,$(HOST_ARCH)),amd64,arm64)
HOST_TOOLS_DIR := $(CURDIR)/.out/host/$(HOST_ARCH)

# Linux hosts run the mirror built by `make host-mirror` (its crates come from
# `make fetch`); macOS developers run it through their cargo.
ifeq ($(HOST_OS),Linux)
FETCH_HOST_MIRROR := fetch-mirror
MIRROR_SERVER_DEPS := host-mirror
MIRROR_SERVER = "$(HOST_TOOLS_DIR)/laputa-mirror"
MIRROR_BIN_DEPS := host-mirror
MIRROR_BIN = $(HOST_TOOLS_DIR)/laputa-mirror
else
FETCH_HOST_MIRROR :=
MIRROR_SERVER_DEPS :=
MIRROR_SERVER = cd $(MIRROR) && $(CARGO) run -j $(CARGO_JOBS) --locked --bin laputa-mirror --
MIRROR_BIN_DEPS := mirror-bin
MIRROR_BIN = $(CURDIR)/$(MIRROR)/target/debug/laputa-mirror
endif

XSH_RELEASE_DIR := $(XSH_ROOT_ABS)/target/release
ifeq ($(HOST_OS),Linux)
# Only a complete release build counts: a partial one (say, cargo built xsh and
# xsht for docs) would run PM's runners against a missing xshi.
XSH_BIN_DIR ?= $(if $(and $(wildcard $(XSH_RELEASE_DIR)/xsh),$(wildcard $(XSH_RELEASE_DIR)/xshi),$(wildcard $(XSH_RELEASE_DIR)/xsht)),$(XSH_RELEASE_DIR),$(HOST_TOOLS_DIR))
else
XSH_BIN_DIR ?= $(XSH_RELEASE_DIR)
endif
XSH ?= $(XSH_BIN_DIR)/xsh
XSHT ?= $(XSH_BIN_DIR)/xsht
XSH_HOST ?= $(XSH)
CARGO ?= cargo
CARGO_JOBS ?= 4

HOST_XSH_ENV = PATH="$(XSH_BIN_DIR):$$PATH" XSH_HOST="$(XSH_HOST)" XSH_ROOT="$(XSH_ROOT_ABS)" XSH_MODULE_PATH="$(CURDIR):$(XSH_ROOT_ABS)/core"
LAPUTA_PROFILE_ENV = XSH_MODULE_PATH="$(CURDIR):$(XSH_ROOT_ABS)/core" XSH_ROOT="$(XSH_ROOT_ABS)"

# The seed, image, and package target architecture.
ARCH ?= $(HOST_ARCH)
SEED = $(HOST_XSH_ENV) $(XSH) seed/seed.xsh --
SEED_ARGS = --arch $(ARCH) --xsh-root "$(XSH_ROOT_ABS)"
PKGDIRS ?= $(sort $(patsubst %/PKGBUILD.xsh,%,$(wildcard packages/*/PKGBUILD.xsh)))
PM_TESTS := $(sort $(wildcard tests/pm/*.xsh))
UPDATE_CHECKSUM_JOBS ?= 8
XSH_NATIVE_BIN_DIR ?= $(XSH_ROOT_ABS)/target/debug

# Docker state removed by `make distclean`.
LAPUTA_IMAGE_REPOSITORIES := laputa-host-tools laputa-package-tools
# Legacy named volumes from before the artifact store moved under .out/.
LEGACY_LAPUTA_VOLUMES := laputa-artifacts-aarch64-v2 laputa-sources-aarch64-v2

# Rootful Docker on Linux leaves the files containers write into .out/ owned
# by root, so derived state is removed from a container there whenever the
# `xsh-test` image (which every such container build needs) exists. macOS
# Docker maps container writes to the host user.
ifeq ($(HOST_OS),Linux)
REMOVE_DERIVED = remove() { \
	    if docker image inspect $(XSH_TEST_IMAGE) >/dev/null 2>&1; then \
	        docker run --rm --pull never --network none --mount type=bind,src=$(CURDIR),dst=/laputa \
	            --workdir /laputa $(XSH_TEST_IMAGE) rm -rf "$$@"; \
	    else rm -rf "$$@"; fi; }; remove
else
REMOVE_DERIVED = rm -rf
endif

MIRROR := mirror
ifneq ($(origin DEPLOY_HOST),undefined)
export DEPLOY_HOST
endif
PNPM_VERSION ?= 12.18.0
PNPM_ROOT ?= target/pnpm

.PHONY: check lint test test-ci test-shard ci-tools ci-pins ci-host-tools test-components-integration test-pm mirror-bin test-system test-xinit test-linux verify store-gc clean distclean fetch fetch-seed seed seed-asterinas-shell seed-smoke \
	need-xsh need-host-xsh host-xsh host-xsh-image host-xsh-core host-xsht host-mirror fetch-mirror mirror-crates xsh-test-pull \
	plan build publish root \
	asterinas-setup asterinas-preflight asterinas-fetch asterinas-build \
	asterinas-test asterinas-boot asterinas-clean asterinas-viability asterinas-shell \
	profile-plan profile-build profile-test profile-boot profile-clean \
	test-pm-native test-pm-docker xsh-native update-checksums \
	installer-image installer-qemu-test \
	installer-qemu-manual \
	mirror mirror-build mirror-test mirror-frontend mirror-demo mirror-build-x86_64-musl deploy-mirror deploy-mirror-fresh preflight-mirror mirror-clean

# xsht-config.ini owns the module path and the excluded fixture and mirror trees.
# xsht finds only *.xsh files; XSH programs installed under other names (boot
# hooks, rootfs commands such as getent) are found by their shebang.
XSH_SHEBANG_SCRIPTS = $(shell git grep -l -e '^\#!/bin/xsh' -- ':!*.xsh' ':!tests/pm/fixtures')
check: need-xsh
	$(HOST_XSH_ENV) $(XSHT) check
	$(HOST_XSH_ENV) $(XSHT) check $(XSH_SHEBANG_SCRIPTS)

lint: need-xsh
	$(HOST_XSH_ENV) $(XSHT) lint

# The suites of `make test`, each `make test-UNIT`. They are the units `make
# test-ci SHARD=INDEX/COUNT` divides between CI jobs; ci/timings.json weights
# them (and tests/system/ci_shards.xsh holds the two lists equal).
TEST_UNITS := pm system xinit linux
test: $(addprefix test-,$(TEST_UNITS))

# `make test` on a Linux host with only git, make, Docker, rg and jaq, such as
# a hosted CI runner: the XSH commit infra/asterinas/inputs.lock pins, the
# xsh-test image that commit's dev/images.lock publishes, host tools, and the
# mirror's crates. With SHARD=INDEX/COUNT it runs one slice of the suites that
# ci/shards.xsh plans, and records what ran under SHARD_RECORDS.
CI_PREPARE = prepared="$$(bash infra/asterinas/prepare-xsh.sh)" && \
	    snapshot="$$(printf '%s\n' "$$prepared" | sed -n 1p)" && test -d "$$snapshot" && \
	    inputs="$$(printf '%s\n' "$$prepared" | sed -n 2p)"
CI_SNAPSHOT_MAKE = $(MAKE) --no-print-directory XSH_ROOT="$$snapshot" XSH_INPUTS="$$inputs"
SHARD ?=
SHARD_RECORDS ?= .out/ci-shard
test-ci:
	@$(CI_PREPARE) && \
	    $(CI_SNAPSHOT_MAKE) ci-host-tools && \
	    $(CI_SNAPSHOT_MAKE) MIRROR_BIN_DEPS= $(if $(SHARD),test-shard,test)

# The host tools CI_TOOLS names (xsh, xsht, mirror), for the jobs that build
# them in parallel and cache them for the test jobs.
ci-tools:
	@$(CI_PREPARE) && $(CI_SNAPSHOT_MAKE) ci-host-tools

test-shard: need-xsh
	@test -n "$(SHARD)" || { echo "make test-shard: SHARD=INDEX/COUNT is required" >&2; exit 2; }
	$(HOST_XSH_ENV) $(XSH) ci/shards.xsh -- run $(SHARD) $(SHARD_RECORDS) $(MAKE) --no-print-directory XSH_ROOT="$(XSH_ROOT_ABS)" MIRROR_BIN_DEPS=

# The cache keys of the host tools as GitHub step outputs, one per product
# (CI_TOOLS names): the pinned XSH commit, the digest of the build recipe, and
# for the mirror the digest of its tracked files. ci-host-tools stamps each
# product with the same digests.
CI_RECIPE_DIGEST = $$(cat Makefile seed/xsh_seed.xsh | $(SHA256) | cut -d ' ' -f 1)
CI_MIRROR_DIGEST = $$(git ls-files -s -- $(MIRROR) | $(SHA256) | cut -d ' ' -f 1)
ci-pins:
	@commit="$$(sed -n 's/^XSH_COMMIT=//p' infra/asterinas/inputs.lock)"; \
	    case "$$commit" in \
	        *[!0-9a-f]*|"") echo "make ci-pins: no XSH_COMMIT in infra/asterinas/inputs.lock" >&2; exit 1 ;; \
	    esac; \
	    [ "$$(printf '%s' "$$commit" | wc -c)" -eq 40 ] || { echo "make ci-pins: XSH_COMMIT is not a full commit id" >&2; exit 1; }; \
	    key="$(HOST_OS)-$(HOST_ARCH)-$$commit-$(CI_RECIPE_DIGEST)"; \
	    echo "xsh=host-xsh-v2-$$key"; \
	    echo "xsht=host-xsht-v2-$$key"; \
	    echo "mirror=host-mirror-v2-$$key-$(CI_MIRROR_DIGEST)"

# The host tools of test-ci, built only when their inputs changed. Compiling
# xsh and xshi, xsht and (after them) the mirror in the xsh-test image takes
# about twenty of the twenty-six minutes of a cold run, while a pinned XSH
# commit changes rarely. Each product records the digest of everything that
# determines it next to its binaries in .out/host/<arch>/: the snapshot's
# source tree (XSH_INPUTS), the Makefile and seed constants that hold the build
# recipe, and for the mirror its tracked files. A matching stamp and present
# binaries skip the image pull and the build; anything else rebuilds. CI
# persists these files with one cache per product, keyed by the same inputs,
# and builds the products in separate jobs (CI_TOOLS=xsh, xsht or mirror).
CI_TOOLS ?= xsh xsht mirror
ci-host-tools:
	@test -n "$(XSH_INPUTS)" || { echo "make ci-host-tools: XSH_INPUTS (prepare-xsh.sh's source digest) is empty" >&2; exit 1; }
	@dir="$(HOST_TOOLS_DIR)"; \
	    xsh_key="$(XSH_INPUTS):$(CI_RECIPE_DIGEST)"; \
	    mirror_key="$$xsh_key:$(CI_MIRROR_DIGEST)"; \
	    select() { \
	        case "$$1" in \
	            xsh) stamp="$$dir/xsh.inputs"; key="$$xsh_key"; tools="$$dir/xsh $$dir/xshi"; build="host-xsh-core" ;; \
	            xsht) stamp="$$dir/xsht.inputs"; key="$$xsh_key"; tools="$$dir/xsht"; build="host-xsht" ;; \
	            mirror) stamp="$$dir/laputa-mirror.inputs"; key="$$mirror_key"; tools="$$dir/laputa-mirror"; build="mirror-crates host-mirror" ;; \
	            *) echo "make ci-host-tools: unknown tool '$$1' (xsh, xsht or mirror)" >&2; return 1 ;; \
	        esac; }; \
	    stale=""; \
	    for name in $(CI_TOOLS); do \
	        select "$$name" || exit 1; \
	        current=1; [ "$$(cat "$$stamp" 2>/dev/null)" = "$$key" ] || current=0; \
	        for tool in $$tools; do [ -x "$$tool" ] || current=0; done; \
	        if [ "$$current" = 1 ]; then echo "$$name current for $$key"; else stale="$$stale $$name"; fi; \
	    done; \
	    if [ -n "$$stale" ]; then $(MAKE) --no-print-directory xsh-test-pull || exit 1; fi; \
	    for name in $$stale; do \
	        select "$$name"; \
	        rm -f "$$stamp"; \
	        $(MAKE) --no-print-directory $$build || exit 1; \
	        printf '%s' "$$key" > "$$stamp"; \
	    done

test-components-integration:
	$(MAKE) test
	$(MAKE) profile-test

# The chunked-publication test serves a real mirror from LAPUTA_MIRROR_BIN.
test-pm: need-xsh $(MIRROR_BIN_DEPS)
	LAPUTA_MIRROR_BIN="$(MIRROR_BIN)" $(HOST_XSH_ENV) $(XSHT) test tests/pm

mirror-bin:
	cd $(MIRROR) && $(CARGO) build -j $(CARGO_JOBS) --locked --bin laputa-mirror

# `xsht test` takes one filter per run.
test-system: need-xsh
	$(HOST_XSH_ENV) $(XSHT) test tests/system
	$(HOST_XSH_ENV) $(XSHT) test tests/integration
	$(HOST_XSH_ENV) bash tests/system/asterinas_host.sh
	$(HOST_XSH_ENV) bash tests/system/asterinas_runners.sh
	$(HOST_XSH_ENV) bash tests/system/asterinas_cpu_budget.sh

test-xinit: need-xsh
	umask 022 && $(HOST_XSH_ENV) $(XSHT) test --fail-fast xinit/tests

test-linux: need-xsh
	$(HOST_XSH_ENV) $(XSHT) test packages/linux/tests
	$(HOST_XSH_ENV) $(XSHT) test packages/linux-headers/tests

# The whole host proof from `make clean`: host tools, fetch, seed, the world,
# publish, root, the installer image and its QEMU proof, the canonical
# profile proof, check, the native suites, mirror-test, and a no-op rebuild,
# one step at a time. Logs and the timing table go to .out/verify/.
VERIFY_HOST_TOOLS := $(if $(filter $(HOST_TOOLS_DIR),$(XSH_BIN_DIR)),host-xsh)
verify: $(VERIFY_HOST_TOOLS)
	@$(MAKE) --no-print-directory need-xsh
	$(HOST_XSH_ENV) $(XSH) seed/verify.xsh -- $(ARCH)

# The artifact store only grows; this removes every artifact that neither the
# last world plan nor a profile's last plan names. Run it between builds, never
# during one.
STORE_GC_PLANS = $(wildcard .out/world/$(ARCH)/plan.json target/laputa/*/build-plan.json)
store-gc: need-xsh
	$(HOST_XSH_ENV) $(XSH) pm.xsh -- store gc --store .out/artifacts/$(ARCH) $(foreach plan,$(STORE_GC_PLANS),--keep $(plan))

override CLEAN_BUILD_OUTPUTS := ./.out/host ./.out/xsh-target ./.out/mirror-target ./.out/seed ./.out/artifacts ./.out/world ./.out/cache ./.out/verify ./target

clean:
	@for directory in ./.out $(CLEAN_BUILD_OUTPUTS); do \
	  if test -L "$$directory" || { test -e "$$directory" && ! test -d "$$directory"; }; then \
	    printf '%s\n' "make clean: $$directory must be a local build directory" >&2; exit 1; \
	  fi; \
	done
	$(MAKE) mirror-clean
	$(REMOVE_DERIVED) $(CLEAN_BUILD_OUTPUTS)

distclean: clean
	$(REMOVE_DERIVED) .cache
	@images="$$(docker image ls --quiet $(foreach repository,$(LAPUTA_IMAGE_REPOSITORIES),--filter reference=$(repository)) | sort -u)"; \
	    if [ -n "$$images" ]; then docker image rm --force $$images; fi
	docker volume rm --force $(LEGACY_LAPUTA_VOLUMES)

# Every target that runs host XSH names this first, so a fresh Linux host
# learns to run `make host-xsh` instead of failing on a missing binary.
need-xsh: need-host-xsh
	@if [ -f ".out/seed/$(ARCH)/manifest.json" ]; then \
	    locked="$$(bash seed/locked-xsh.sh "$(CURDIR)")" || exit 1; \
	    commit="$$( $(HOST_XSH_ENV) $(XSH) seed/manifest-commit.xsh -- ".out/seed/$(ARCH)/manifest.json" )" || exit 1; \
	    git -C "$(XSH_ROOT_ABS)" merge-base --is-ancestor "$$locked" "$$commit" || { \
	        echo "XSH seed commit $$commit does not contain locked XSH commit $$locked; run \`make seed\`" >&2; exit 1; }; \
	fi

need-host-xsh:
	@for tool in "$(XSH)" "$(XSHT)"; do \
	    command -v "$$tool" >/dev/null || { \
	        echo "no host XSH at $$tool: run \`make host-xsh\` (Linux), or build $(XSH_ROOT_ABS) with cargo build --release" >&2; exit 1; }; \
	done

# Host tools for a Linux host with only git, make, and Docker: static musl
# xsh/xshi/xsht for the host architecture, built in XSH's `xsh-test` image
# (XSH_ROOT's Dockerfile.test) with Docker Buildx, so no XSH or Rust is needed
# to start. The cargo invocations are the seed build's
# (seed/xsh_seed.xsh::xsh_seed_cargo_build_argv and
# xsh_seed_cargo_test_tool_argv) for the host triple, with the same target
# dir and crate registry. The features and musl rustflags are read from the
# seed module's constants, so this build and `make seed` for the host arch
# share every compiled unit; tests/system/seed.xsh compares both for each
# architecture. Shipped xsh and
# xshi are built without native-test seams; xsht is the only product that
# enables them, in its own invocation.
# It is networked only while the image or XSH_ROOT's crates are missing; the
# registry stamp is the one `make fetch` writes. Each Dockerfile.test pins its
# own nightly and these builds run offline, so the tag names the Dockerfile's
# digest (seed/xsh_seed.xsh::xsh_seed_build_image derives the same tag).
SHA256 := $(if $(filter Darwin,$(HOST_OS)),shasum -a 256,sha256sum)
XSH_TEST_IMAGE := xsh-test:$(if $(wildcard $(XSH_ROOT_ABS)/Dockerfile.test),$(shell $(SHA256) "$(XSH_ROOT_ABS)/Dockerfile.test" | cut -c 1-16),missing-dockerfile)
XSH_SEED_SOURCE := $(CURDIR)/seed/xsh_seed.xsh
xsh_seed_const = $(or $(shell sed -n 's/^const $(1) = "\(.*\)"$$/\1/p' "$(XSH_SEED_SOURCE)"),$(error $(XSH_SEED_SOURCE) defines no const $(1)))
XSH_SEED_FEATURES := $(call xsh_seed_const,xsh_seed_features)
XSH_SEED_TEST_TOOL_FEATURES := $(call xsh_seed_const,xsh_seed_test_tool_features)
CARGO_REGISTRY := $(CURDIR)/.cache/cargo/registry
CARGO_GIT := $(CURDIR)/.cache/cargo/git
CARGO_REGISTRY_STAMP := $(CURDIR)/.cache/cargo/Cargo.lock.sha256
XSH_CARGO_TARGET := $(CURDIR)/.out/xsh-target
MIRROR_CARGO_TARGET := $(CURDIR)/.out/mirror-target
HOST_RUSTFLAGS_VAR := CARGO_TARGET_$(if $(filter x86_64,$(HOST_ARCH)),X86_64,AARCH64)_UNKNOWN_LINUX_MUSL_RUSTFLAGS
MUSL_RUSTFLAGS := $(call xsh_seed_const,xsh_seed_musl_rustflags)
HOST_DOCKER_RUN = docker run --rm --pull never --platform $(HOST_DOCKER_PLATFORM)
HOST_CARGO_FETCH = $(HOST_DOCKER_RUN) \
	--mount type=bind,src=$(CARGO_REGISTRY),dst=/root/.cargo/registry \
	--mount type=bind,src=$(CARGO_GIT),dst=/root/.cargo/git \
	--workdir /work
HOST_CARGO_BUILD = $(HOST_DOCKER_RUN) --network none \
	--mount type=bind,src=$(CARGO_REGISTRY),dst=/root/.cargo/registry \
	--mount type=bind,src=$(CARGO_GIT),dst=/root/.cargo/git \
	--workdir /work \
	--env CARGO_TARGET_DIR=/target \
	--env CARGO_NET_OFFLINE=true \
	--env CARGO_PROFILE_RELEASE_LTO=false \
	--env CARGO_PROFILE_RELEASE_INCREMENTAL=true \
	--env "$(HOST_RUSTFLAGS_VAR)=$(MUSL_RUSTFLAGS)"

# `host-xsh` is its three steps in order: the image and crates, then xsh and
# xshi, then xsht. CI builds the last two in separate jobs.
host-xsh: host-xsh-core host-xsht
	@echo "host tools $(HOST_TOOLS_DIR)"

host-xsh-image:
	@case "$(HOST_OS)/$(HOST_ARCH)" in Linux/aarch64|Linux/x86_64|Darwin/aarch64) ;; \
	    *) echo "make host-xsh: unsupported host $(HOST_OS)/$(HOST_ARCH)" >&2; exit 1 ;; esac
	@test -f "$(XSH_ROOT_ABS)/Dockerfile.test" -a -f "$(XSH_ROOT_ABS)/Cargo.lock" -a -f "$(XSH_ROOT_ABS)/.cargo/config.toml" || \
	    { echo "make host-xsh: XSH_ROOT=$(XSH_ROOT_ABS) is not an XSH checkout" >&2; exit 1; }
	@docker image inspect $(XSH_TEST_IMAGE) >/dev/null 2>&1 || docker buildx version >/dev/null 2>&1 || \
	    { echo "make host-xsh: building $(XSH_TEST_IMAGE) needs Docker Buildx (Ubuntu and Debian: apt-get install docker-buildx)" >&2; exit 1; }
	docker image inspect $(XSH_TEST_IMAGE) >/dev/null 2>&1 || \
	    docker buildx build --load --platform $(HOST_DOCKER_PLATFORM) --tag $(XSH_TEST_IMAGE) --file "$(XSH_ROOT_ABS)/Dockerfile.test" "$(XSH_ROOT_ABS)"
	mkdir -p "$(CARGO_REGISTRY)" "$(CARGO_GIT)" "$(XSH_CARGO_TARGET)" "$(HOST_TOOLS_DIR)"
	@lock="$$($(SHA256) "$(XSH_ROOT_ABS)/Cargo.lock" | cut -d ' ' -f 1):$$($(SHA256) "$(XSH_ROOT_ABS)/.cargo/config.toml" | cut -d ' ' -f 1)"; \
	    if [ "$$(cat "$(CARGO_REGISTRY_STAMP)" 2>/dev/null)" != "$$lock" ]; then \
	        echo "fetching XSH crates for $(XSH_ROOT_ABS)/Cargo.lock"; \
	        $(HOST_CARGO_FETCH) --mount type=bind,src=$(XSH_ROOT_ABS),dst=/work,readonly \
	            $(XSH_TEST_IMAGE) cargo fetch --locked && \
	        printf '%s' "$$lock" > "$(CARGO_REGISTRY_STAMP)"; \
	    fi

host-xsh-core: host-xsh-image
	$(HOST_CARGO_BUILD) \
	    --mount type=bind,src=$(XSH_ROOT_ABS),dst=/work,readonly \
	    --mount type=bind,src=$(XSH_CARGO_TARGET),dst=/target \
	    $(XSH_TEST_IMAGE) cargo build --locked --offline --release -j $(CARGO_JOBS) --target $(HOST_TRIPLE) \
	    -p xsh -p xshi --no-default-features --features "$(XSH_SEED_FEATURES)" --bin xsh --bin xshi
	@for tool in xsh xshi; do \
	    cp "$(XSH_CARGO_TARGET)/$(HOST_TRIPLE)/release/$$tool" "$(HOST_TOOLS_DIR)/$$tool.tmp" && \
	    chmod 755 "$(HOST_TOOLS_DIR)/$$tool.tmp" && mv -f "$(HOST_TOOLS_DIR)/$$tool.tmp" "$(HOST_TOOLS_DIR)/$$tool" || exit 1; \
	done

host-xsht: host-xsh-image
	$(HOST_CARGO_BUILD) \
	    --mount type=bind,src=$(XSH_ROOT_ABS),dst=/work,readonly \
	    --mount type=bind,src=$(XSH_CARGO_TARGET),dst=/target \
	    $(XSH_TEST_IMAGE) cargo build --locked --offline --release -j $(CARGO_JOBS) --target $(HOST_TRIPLE) \
	    -p xsht --no-default-features --features $(XSH_SEED_TEST_TOOL_FEATURES) --bin xsht
	@cp "$(XSH_CARGO_TARGET)/$(HOST_TRIPLE)/release/xsht" "$(HOST_TOOLS_DIR)/xsht.tmp" && \
	    chmod 755 "$(HOST_TOOLS_DIR)/xsht.tmp" && mv -f "$(HOST_TOOLS_DIR)/xsht.tmp" "$(HOST_TOOLS_DIR)/xsht"

# The published xsh-test image XSH_ROOT's dev/images.lock names, tagged as the
# image `make host-xsh` would build, when its Dockerfile.test digest matches.
xsh-test-pull:
	@lock="$(XSH_ROOT_ABS)/dev/images.lock"; \
	    image="$$(sed -n 1p "$$lock")"; digest="$$(sed -n 2p "$$lock")"; \
	    [ -n "$$image" ] && [ "$$digest" = "$$($(SHA256) "$(XSH_ROOT_ABS)/Dockerfile.test" | cut -d ' ' -f 1)" ] || \
	        { echo "make xsh-test-pull: $$lock does not name the image for $(XSH_ROOT_ABS)/Dockerfile.test" >&2; exit 1; }; \
	    docker image inspect $(XSH_TEST_IMAGE) >/dev/null 2>&1 || \
	        { docker pull --platform $(HOST_DOCKER_PLATFORM) "$$image" && docker tag "$$image" $(XSH_TEST_IMAGE); }

# The mirror for a host without a Rust toolchain: the same `xsh-test` image
# and flags build a static laputa-mirror into .out/host/<host arch>/, offline
# from the crates `make fetch` stores. The toolchain file's channel is passed
# as RUSTUP_TOOLCHAIN so offline rustup uses that installed nightly instead of
# syncing the file's component list; mirror/rust-toolchain.toml must name the
# nightly XSH's Dockerfile.test installs, which is XSH_ROOT's rust-toolchain.toml
# channel; host-mirror refuses a mismatch.
MIRROR_TOOLCHAIN := $(shell sed -n 's/^channel *= *"\(.*\)"/\1/p' $(MIRROR)/rust-toolchain.toml)
XSH_TOOLCHAIN := $(shell sed -n 's/^channel *= *"\(.*\)"/\1/p' "$(XSH_ROOT_ABS)/rust-toolchain.toml" 2>/dev/null)
host-mirror:
	@[ -n "$(MIRROR_TOOLCHAIN)" ] && [ "$(MIRROR_TOOLCHAIN)" = "$(XSH_TOOLCHAIN)" ] || \
	    { echo "make host-mirror: $(MIRROR)/rust-toolchain.toml channel '$(MIRROR_TOOLCHAIN)' is not XSH_ROOT's '$(XSH_TOOLCHAIN)'" >&2; exit 1; }
	mkdir -p "$(CARGO_GIT)" "$(MIRROR_CARGO_TARGET)" "$(HOST_TOOLS_DIR)"
	$(HOST_CARGO_BUILD) --env RUSTUP_TOOLCHAIN=$(MIRROR_TOOLCHAIN) \
	    --mount type=bind,src=$(CURDIR)/$(MIRROR),dst=/work,readonly \
	    --mount type=bind,src=$(MIRROR_CARGO_TARGET),dst=/target \
	    $(XSH_TEST_IMAGE) cargo build --locked --offline --release -j $(CARGO_JOBS) --target $(HOST_TRIPLE) --bin laputa-mirror
	cp "$(MIRROR_CARGO_TARGET)/$(HOST_TRIPLE)/release/laputa-mirror" "$(HOST_TOOLS_DIR)/laputa-mirror.tmp"
	chmod 755 "$(HOST_TOOLS_DIR)/laputa-mirror.tmp"
	mv -f "$(HOST_TOOLS_DIR)/laputa-mirror.tmp" "$(HOST_TOOLS_DIR)/laputa-mirror"

# Offline: static musl xsh/xshi/xsht and core.tar.xz from XSH_ROOT under
# .out/seed/$(ARCH), requiring the published package-tools image. Incremental through the
# cargo target dir in .out/xsh-target.
seed: need-host-xsh
	$(SEED) build $(SEED_ARGS) --jobs $(CARGO_JOBS)

# Offline: build the ordinary seed plus xshi's Laputa Asterinas integration
# feature. Only the Asterinas shell proof consumes this variant.
seed-asterinas-shell: need-host-xsh
	$(SEED) build $(SEED_ARGS) --jobs $(CARGO_JOBS) --asterinas-shell

# Offline proof that the seed runs in package-tools with --network none.
seed-smoke: need-xsh
	$(SEED) smoke $(SEED_ARGS)

# Package builds on the seed (seed/world.xsh). `plan` and `build` run PM in
# package-tools with --network none, the checkout and source cache read-only,
# and the artifact store at .out/artifacts/$(ARCH); the plan lands in
# .out/world/$(ARCH)/plan.json. Select PKGS="a b" (their closures), STOP=pre-cmake
# (every package whose build closure needs neither cmake nor linux), or
# neither (every package). The store is the build cache: an unchanged rebuild
# reuses every artifact.
#
# Containers have no network, so only the host talks to the loopback mirror:
# `publish` builds the same selection, then uploads that plan's artifacts
# from the host (never a stale plan), and `root`
# imports PKGS from the mirror into a fresh store on the host, then composes,
# inspects, and runs that root in an offline container
# (.out/world/$(ARCH)/root/). Both need `make mirror` running.
WORLD = $(HOST_XSH_ENV) $(XSH) seed/world_cli.xsh --
PKGS ?=
STOP ?=
JOBS ?= 4
MIRROR_URL ?= http://127.0.0.1:$(MIRROR_PORT)
WORLD_SELECTION = $(foreach package,$(PKGS),--package $(package)) $(if $(STOP),--stop $(STOP))

plan: need-xsh
	$(WORLD) plan --arch $(ARCH) $(WORLD_SELECTION)

build: need-xsh
	$(WORLD) build --arch $(ARCH) --jobs $(JOBS) $(WORLD_SELECTION)

publish: need-xsh
	$(WORLD) publish --arch $(ARCH) --jobs $(JOBS) --repo $(MIRROR_URL) $(WORLD_SELECTION)

root: need-xsh
	$(REMOVE_DERIVED) .out/world/$(ARCH)/root
	$(WORLD) root --arch $(ARCH) --jobs $(JOBS) --repo $(MIRROR_URL) $(WORLD_SELECTION)

# Fetch every pinned upstream source the recipes use on ARCH (the LLVM seed
# included), sha256-verified into the content-addressed
# cache at $(SOURCE_CACHE)/sha256/<hash>, which `make mirror` serves, plus the
# seed inputs. Builds read that cache or LAPUTA_MIRROR and never contact
# upstream hosts.
SOURCE_CACHE ?= $(CURDIR)/.cache/sources
fetch: fetch-seed $(FETCH_HOST_MIRROR)
	$(HOST_XSH_ENV) LAPUTA_SOURCE_CACHE="$(SOURCE_CACHE)" $(XSH) pm.xsh -- sources fetch --repo . --all --target $(ARCH)-linux-musl

# The mirror's crates for `make host-mirror`, in the image `fetch-seed` provides.
fetch-mirror: fetch-seed
	@$(MAKE) --no-print-directory mirror-crates

# Cargo fetches the mirror's git dependencies itself: the git in the xsh-test
# image of the XSH commit infra/asterinas/inputs.lock pins has no HTTPS
# transport.
mirror-crates:
	mkdir -p "$(CARGO_REGISTRY)" "$(CARGO_GIT)"
	$(HOST_CARGO_FETCH) --env CARGO_NET_GIT_FETCH_WITH_CLI=false --mount type=bind,src=$(CURDIR)/$(MIRROR),dst=/work,readonly $(XSH_TEST_IMAGE) cargo fetch --locked

# The networked seed inputs: XSH's crates for XSH_ROOT's Cargo.lock in
# .cache/cargo, the xsh-test image (XSH's Dockerfile.test), and the
# published host-tools and package-tools images.
fetch-seed: need-host-xsh
	$(SEED) fetch $(SEED_ARGS)

# The typed profile CLI is the sole core-system orchestration surface. The
# canonical profile is the Tinyland Ghostty kiosk; it needs a virgl-capable
# host QEMU and GPU render node (docs/QEMU.md).
profile-plan: need-xsh
	$(LAPUTA_PROFILE_ENV) $(XSH_HOST) laputa.xsh -- plan qemu-tinyland-ghostty

profile-build: need-xsh
	$(LAPUTA_PROFILE_ENV) $(XSH_HOST) laputa.xsh -- build qemu-tinyland-ghostty

profile-test: need-xsh
	$(LAPUTA_PROFILE_ENV) $(XSH_HOST) laputa.xsh -- test qemu-tinyland-ghostty

profile-boot: need-xsh
	$(LAPUTA_PROFILE_ENV) $(XSH_HOST) laputa.xsh -- boot qemu-tinyland-ghostty

profile-clean:
	$(LAPUTA_PROFILE_ENV) $(XSH_HOST) laputa.xsh -- clean qemu-tinyland-ghostty

# Install Firecracker locally, build the pinned Asterinas PVH kernel, and boot
# a small serial smoke initramfs under KVM.
asterinas-setup:
	bash infra/asterinas/setup.sh

# Check the supported host and pinned input identities without changing files.
asterinas-preflight:
	bash infra/asterinas/preflight.sh

# Fetch pinned Asterinas, toolchain, Firecracker, XSH, seed, and package inputs.
asterinas-fetch:
	bash infra/asterinas/fetch.sh

# Build a PM runtime generation, ext2 root, initramfs, and immutable VM bundle.
asterinas-build:
	bash infra/asterinas/viability.sh build

# Boot the Laputa bundle under Asterinas in Firecracker and run guest checks.
asterinas-test:
	bash infra/asterinas/viability.sh test

# Boot the interactive Laputa xshi profile in Firecracker.
asterinas-boot:
	bash infra/asterinas/viability.sh boot

# Remove all checkout build outputs and fetched caches for a cold rebuild.
asterinas-clean:
	bash infra/asterinas/clean.sh

# Legacy alias for asterinas-test.
asterinas-viability:
	bash infra/asterinas/viability.sh test

# Legacy alias for asterinas-boot.
asterinas-shell:
	bash infra/asterinas/viability.sh boot

# Host-native PM suite on Linux against the checked-out debug XSH.
test-pm-native: xsh-native
	@mkdir -p target/coverage/pm-native
	@set -eu; for suite in $(PM_TESTS); do \
	    name=$${suite##*/}; name=$${name%.xsh}; \
	    PATH="$(XSH_NATIVE_BIN_DIR):$$PATH" \
	    XSH_HOST="$(XSH_NATIVE_BIN_DIR)/xsh" \
	    XSH_MODULE_PATH="$(CURDIR)" \
	    "$(XSH_NATIVE_BIN_DIR)/xsht" test --cov --cov-json "target/coverage/pm-native/$$name.json" "$$suite"; \
	done

xsh-native:
	$(CARGO) build -j $(CARGO_JOBS) --manifest-path "$(XSH_ROOT_ABS)/Cargo.toml" -p xsh -p xshi -p xsht --bin xsh --bin xshi --bin xsht

# The full PM suite inside package-tools with the seed mounted, offline.
test-pm-docker: need-xsh
	$(SEED) smoke $(SEED_ARGS) tests/pm

update-checksums: need-xsh
	@printf '%s\n' $(PKGDIRS) | xargs -n 1 -P $(UPDATE_CHECKSUM_JOBS) sh -c 'pkg="$$1"; name="$${pkg#packages/}"; XSH_MODULE_PATH="$(CURDIR)" $(XSH) pm.xsh -- repo update-checksums --repo . "$$name"' sh

# Installer workflows are not part of the canonical profile lifecycle.
# Both import ARCH's installer roots from the local mirror, so they need
# `make mirror` running and `make publish` done; the QEMU proof builds its own
# smoke-mode image, then installs and boots it (KVM on x86_64).
installer-image: need-xsh
	$(HOST_XSH_ENV) LAPUTA_REPO_URL="$(MIRROR_URL)" $(XSH_HOST) build-installer-common.xsh -- $(ARCH)

installer-qemu-test: need-xsh
	$(HOST_XSH_ENV) LAPUTA_REPO_URL="$(MIRROR_URL)" LAPUTA_INSTALLER_ARCH=$(ARCH) $(XSH_HOST) installer-qemu-test.xsh

installer-qemu-manual: need-xsh
	$(HOST_XSH_ENV) LAPUTA_REPO_URL="$(MIRROR_URL)" $(XSH_HOST) installer-qemu-manual.xsh

# The mirror is a host tool; cargo must run inside mirror/ so its
# rust-toolchain.toml applies.
mirror-build:
	cd $(MIRROR) && $(CARGO) build -j $(CARGO_JOBS) --locked

# Local-only mirror on http://127.0.0.1:$(MIRROR_PORT): packages under
# .out/mirror (derived), the fetched source cache served read-only at
# /sources/sha256/<hash>. No auth; loopback only.
MIRROR_PORT ?= 3000
MIRROR_DATA ?= $(CURDIR)/.out/mirror
mirror: $(MIRROR_SERVER_DEPS)
	mkdir -p "$(MIRROR_DATA)" "$(SOURCE_CACHE)/sha256"
	$(MIRROR_SERVER) --local "$(MIRROR_DATA)" --listen "127.0.0.1:$(MIRROR_PORT)" --sources "$(SOURCE_CACHE)"

# Linux hosts test the mirror in `xsh-test` the way `host-mirror` builds it,
# offline from the crates `make fetch` stores, so no host Rust is needed.
ifeq ($(HOST_OS),Linux)
mirror-test:
	sh infra/mirror/test.sh
	mkdir -p "$(CARGO_GIT)" "$(MIRROR_CARGO_TARGET)"
	$(HOST_CARGO_BUILD) --env RUSTUP_TOOLCHAIN=$(MIRROR_TOOLCHAIN) \
	    --mount type=bind,src=$(CURDIR)/$(MIRROR),dst=/work,readonly \
	    --mount type=bind,src=$(MIRROR_CARGO_TARGET),dst=/target \
	    $(XSH_TEST_IMAGE) cargo test --locked --offline -j $(CARGO_JOBS) --target $(HOST_TRIPLE)
else
mirror-test:
	sh infra/mirror/test.sh
	cd $(MIRROR) && $(CARGO) test -j $(CARGO_JOBS) --locked
endif

mirror-build-x86_64-musl:
	mkdir -p $(MIRROR)/target/docker-output
	cd $(MIRROR) && docker buildx build \
	  --platform linux/amd64 \
	  --output type=local,dest=target/docker-output \
	  .

mirror-frontend:
	cd $(MIRROR) && npm install --global --prefix "$(PNPM_ROOT)" --ignore-scripts "pnpm@$(PNPM_VERSION)"
	cd $(MIRROR) && "$(PNPM_ROOT)/bin/pnpm" install --frozen-lockfile
	cd $(MIRROR) && "$(PNPM_ROOT)/bin/pnpm" run build

# Interactive passkey walkthrough on http://localhost:3000; see mirror/examples/demo.rs.
mirror-demo: mirror-frontend
	cd $(MIRROR) && $(CARGO) run -j $(CARGO_JOBS) --example demo

preflight-mirror:
	./infra/mirror/deploy.sh --preflight

# Run all read-only checks before building; the deploy script repeats preflight
# before it reconciles Cloudflare and the host.
deploy-mirror:
	./infra/mirror/deploy.sh --preflight
	$(MAKE) mirror-build-x86_64-musl mirror-frontend
	./infra/mirror/deploy.sh

# One-time reset path: after the replacement route is healthy, clear every R2
# object, restart the mirror, and only then retire the old tunnel.
deploy-mirror-fresh:
	./infra/mirror/deploy.sh --preflight
	$(MAKE) mirror-build-x86_64-musl mirror-frontend
	./infra/mirror/deploy.sh --fresh-start

mirror-clean:
	@for directory in ./mirror ./mirror/target ./mirror/target/docker-output ./mirror/static ./mirror/static/js; do \
	  if test -L "$$directory" || { test -e "$$directory" && ! test -d "$$directory"; }; then \
	    printf '%s\n' "make mirror-clean: $$directory must be a local build directory" >&2; exit 1; \
	  fi; \
	done
	@for artifact in ./mirror/static/js/auth.js ./mirror/static/js/settings.js; do \
	  if test -L "$$artifact" || { test -e "$$artifact" && ! test -f "$$artifact"; }; then \
	    printf '%s\n' "make mirror-clean: $$artifact must be a local build file" >&2; exit 1; \
	  fi; \
	done
	rm -rf -- ./mirror/target/docker-output
	rm -f -- ./mirror/static/js/auth.js ./mirror/static/js/settings.js

BENCH_XSH_ROOT ?= $(XSH_ROOT_ABS)
BENCH_BIN_DIR ?= $(BENCH_XSH_ROOT)/target/$(HOST_TRIPLE)/verification
BENCH_XSH ?= $(BENCH_BIN_DIR)/xsh
BENCH_XSHT ?= $(BENCH_BIN_DIR)/xsht
TIER ?= change
FULL ?= 0

.PHONY: bench bench-check bench-list
bench:
	@test -x "$(BENCH_XSH)" || { printf '%s\n' "preflight: missing verification xsh $(BENCH_XSH); set XSH_ROOT= to the XSH checkout with built verification binaries; affected: selected workloads; nothing ran" >&2; exit 1; }
	@BENCH_XSH_ROOT="$(BENCH_XSH_ROOT)" BENCH_XSH="$(BENCH_XSH)" BENCH_XSHT="$(BENCH_XSHT)" XSH_MODULE_PATH="$(CURDIR):$(BENCH_XSH_ROOT)/core" "$(BENCH_XSH)" bench/bench.xsh -- $(if $(filter 1,$(DRY_RUN)),dry,run) "$(TIER)" "$(WORKLOADS)" "$(AREAS)" "$(SKIP)" "$(FULL)" "$(BENCH_XSHT)"
bench-check:
	@test -x "$(BENCH_XSH)" || { printf '%s\n' "preflight: missing verification xsh $(BENCH_XSH); set XSH_ROOT= to the XSH checkout with built verification binaries; affected: selected workloads; nothing ran" >&2; exit 1; }
	@BENCH_XSH_ROOT="$(BENCH_XSH_ROOT)" BENCH_XSH="$(BENCH_XSH)" BENCH_XSHT="$(BENCH_XSHT)" XSH_MODULE_PATH="$(CURDIR):$(BENCH_XSH_ROOT)/core" "$(BENCH_XSH)" bench/bench.xsh -- check "$(TIER)" "$(WORKLOADS)" "$(AREAS)" "$(SKIP)" "$(FULL)" "$(BENCH_XSHT)"
bench-list:
	@test -x "$(BENCH_XSH)" || { printf '%s\n' "preflight: missing verification xsh $(BENCH_XSH); set XSH_ROOT= to the XSH checkout with built verification binaries; affected: registry; nothing ran" >&2; exit 1; }
	@BENCH_XSH_ROOT="$(BENCH_XSH_ROOT)" BENCH_XSH="$(BENCH_XSH)" BENCH_XSHT="$(BENCH_XSHT)" XSH_MODULE_PATH="$(CURDIR):$(BENCH_XSH_ROOT)/core" "$(BENCH_XSH)" bench/bench.xsh -- list "$(TIER)" "" "" "" "$(FULL)" "$(BENCH_XSHT)"

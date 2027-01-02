# Single entry point for the Laputa monorepo.
#
# XSH is co-developed in its own checkout at XSH_ROOT. Host tools default to
# its release binaries; PM loads PKGBUILD modules and spawns XSH runners at
# runtime, and those resolve `pm.*` imports only through XSH_MODULE_PATH,
# which xsht-config.ini cannot provide.
#
# When XSH_ROOT has no release build, the host tools are the published XSH
# release that infra/asterinas/inputs.lock pins (ci/xsh-release), downloaded and
# checked by `make host-xsh` into .out/host/<host arch>/: nothing compiles XSH
# here. XSH_ROOT still supplies the module tree (core/, which includes the test
# support modules no release ships) and the `xsh-test` image the mirror builds in.

# A linked git worktree's `../xsh` is not beside its checkout; the shared
# checkout sits beside the main repository root. Fall back to that when the
# worktree has no `../xsh` of its own, so host-XSH targets resolve core/.
GIT_COMMON_DIR := $(shell git -C "$(CURDIR)" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
MAIN_CHECKOUT := $(if $(GIT_COMMON_DIR),$(abspath $(GIT_COMMON_DIR)/..))
XSH_ROOT ?= $(if $(wildcard ../xsh/core),../xsh,$(if $(and $(MAIN_CHECKOUT),$(wildcard $(MAIN_CHECKOUT)/../xsh/core)),$(MAIN_CHECKOUT)/../xsh,../xsh))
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
TLS_FIXTURE_BIN = $(HOST_TOOLS_DIR)/trust-fixture-server
else
FETCH_HOST_MIRROR :=
MIRROR_SERVER_DEPS :=
MIRROR_SERVER = cd $(MIRROR) && $(CARGO) run -j $(CARGO_JOBS) --locked --bin laputa-mirror --
MIRROR_BIN_DEPS := mirror-bin
MIRROR_BIN = $(CURDIR)/$(MIRROR)/target/debug/laputa-mirror
TLS_FIXTURE_BIN = $(CURDIR)/$(TRUST_FIXTURE)/target/debug/trust-fixture-server
endif

XSH_RELEASE_DIR := $(XSH_ROOT_ABS)/target/release
# Only a complete release build counts.
XSH_BIN_DIR ?= $(if $(and $(wildcard $(XSH_RELEASE_DIR)/xsh),$(wildcard $(XSH_RELEASE_DIR)/xsht)),$(XSH_RELEASE_DIR),$(HOST_TOOLS_DIR))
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
SEED_ARGS = --arch $(ARCH) --xsh-root "$(XSH_ROOT_ABS)" $(if $(SEED_SOURCE),,--release)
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
TRUST_FIXTURE := tests/pm/fixtures/trust-server
MIRROR_BINS := -p laputa-mirror --bin laputa-mirror
ifneq ($(origin DEPLOY_HOST),undefined)
export DEPLOY_HOST
endif
PNPM_ROOT ?= $(MIRROR)/target/pnpm

.PHONY: check lint test test-root test-ci test-ci-root ci-pins ci-keys ci-host-tools test-components-integration test-pm mirror-bin test-system test-xinit test-linux test-bench verify store-gc clean distclean fetch fetch-check fetch-seed seed seed-smoke \
	need-xsh need-host-xsh host-xsh vmlib host-mirror fetch-mirror mirror-crates xsh-test-pull xsh-test-image \
	plan build publish root \
	firecracker-fetch test-trust-guest-qemu test-firecracker-proof test-firecracker test-firecracker-restore test-firecracker-density \
	test-firecracker-persistent bench-firecracker-persistent \
	asterinas-setup asterinas-preflight asterinas-fetch asterinas-build \
	asterinas-test asterinas-boot asterinas-clean asterinas-viability asterinas-shell \
	profile-plan profile-build profile-test profile-boot profile-clean census-workstation wifi-workstation terminal-workstation remote-workstation \
	test-pm-native test-pm-docker xsh-native update-checksums \
	installer-profile installer-image installer-census installer-qemu-test installer-disk-test \
	installer-generation-test installer-update-test installer-qemu-manual \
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

test: test-pm test-system test-xinit test-linux test-bench

# The files with tests that only root can run, which `make test` skips for anyone else.
ROOT_TESTS = tests/system/backup.xsh tests/system/installed_disk_flush.xsh
test-root: need-xsh
	umask 022 && $(HOST_XSH_ENV) $(XSHT) test $(ROOT_TESTS)

# `make test` on a Linux host with only git, make, Docker, curl, tar, xz, rg and jaq, such
# as a hosted CI runner: the XSH release infra/asterinas/inputs.lock pins (host tools,
# no compiling), the XSH commit's source snapshot for the xsh-test image the mirror
# builds in, and the mirror's crates. The snapshot is prepared by XSH, so the host tools
# come first: test-ci installs them, and ci-pins expects them already installed.
CI_PREPARE = prepared="$$($(HOST_XSH_ENV) $(XSH) infra/asterinas/prepare-xsh.xsh)" && \
	    snapshot="$$(printf '%s\n' "$$prepared" | sed -n 1p)" && test -d "$$snapshot"
CI_SNAPSHOT_MAKE = $(MAKE) --no-print-directory XSH_ROOT="$$snapshot"
test-ci: host-xsh
	@$(CI_PREPARE) && \
	    $(CI_SNAPSHOT_MAKE) ci-host-tools && \
	    $(CI_SNAPSHOT_MAKE) MIRROR_BIN_DEPS= test

# What `make test-ci` had to skip, run as root after it.
test-ci-root: host-xsh
	@$(CI_PREPARE) && $(CI_SNAPSHOT_MAKE) test-root

# What decides the mirror apart from its tracked files: the commands its build runs, as
# make expands them for the snapshot (XSH_ROOT), which name the xsh-test image (the
# digest of its Dockerfile.test) and the toolchain. The stamp of ci-host-tools and the
# CI cache key use this digest, so neither an edit to another part of this Makefile nor
# an XSH pin move that leaves the image alone rebuilds the mirror.
CI_MIRROR_DIGEST = $$({ $(MAKE) -n --no-print-directory mirror-crates host-mirror; git ls-files -s -- $(MIRROR) $(TRUST_FIXTURE); } | $(SHA256) | cut -d ' ' -f 1)

# The cache key of the mirror, as a GitHub step output.
ci-pins: need-host-xsh
	@$(CI_PREPARE) && $(CI_SNAPSHOT_MAKE) ci-keys

ci-keys:
	@echo "mirror=host-mirror-v4-$(HOST_OS)-$(HOST_ARCH)-$(CI_MIRROR_DIGEST)"

# The host tools of test-ci: the pinned XSH release, which `make host-xsh` downloads and
# verifies in a couple of seconds, and the mirror, which compiles in the xsh-test image
# (about two minutes) and is built only when its inputs changed. The mirror records the
# digest of everything that determines it next to its binary in .out/host/<arch>/; a
# matching stamp and a present binary skip the image pull and the build. CI persists
# the mirror with a cache keyed by the same digest.
ci-host-tools: host-xsh
	@dir="$(HOST_TOOLS_DIR)"; \
	    mirror_key="$(CI_MIRROR_DIGEST)"; \
	    if [ "$$(cat "$$dir/laputa-mirror.inputs" 2>/dev/null)" = "$$mirror_key" ] && [ -x "$$dir/laputa-mirror" ] && [ -x "$$dir/trust-fixture-server" ]; then \
	        echo "mirror current for $$mirror_key"; \
	    else \
	        $(MAKE) --no-print-directory xsh-test-pull || exit 1; \
	        rm -f "$$dir/laputa-mirror.inputs"; \
	        $(MAKE) --no-print-directory mirror-crates host-mirror || exit 1; \
	        printf '%s' "$$mirror_key" > "$$dir/laputa-mirror.inputs"; \
	    fi

test-components-integration:
	$(MAKE) test
	$(MAKE) profile-test

# The chunked-publication test serves a real mirror from LAPUTA_MIRROR_BIN, and the
# trust tests serve their fixtures from LAPUTA_TLS_FIXTURE_BIN.
test-pm: need-xsh $(MIRROR_BIN_DEPS)
	LAPUTA_MIRROR_BIN="$(MIRROR_BIN)" LAPUTA_TLS_FIXTURE_BIN="$(TLS_FIXTURE_BIN)" $(HOST_XSH_ENV) $(XSHT) test tests/pm

mirror-bin:
	cd $(MIRROR) && $(CARGO) build -j $(CARGO_JOBS) --locked $(MIRROR_BINS)
	cd $(TRUST_FIXTURE) && $(CARGO) build -j $(CARGO_JOBS) --locked -p trust-fixture-server

# `xsht test` takes one filter per run.
TRUST_DIRECT_PROOF = tests/system/trust_guest.xsh::trust_guest_power_cut_at_every_journal_fsync_recovers_forward

# Experimental opt-in direct-kernel proof: QEMU stays the default; Firecracker
# runs the same offline proof with no network device.
test-trust-guest-qemu: need-xsh
	$(HOST_XSH_ENV) $(XSHT) test --jobs 1 --timeout 240s --exact-id $(TRUST_DIRECT_PROOF)

firecracker-fetch: host-xsh
	$(HOST_XSH_ENV) $(XSH) infra/asterinas/fetch-firecracker.xsh

test-firecracker-proof: need-xsh firecracker-fetch
	LAPUTA_VM_BACKEND=firecracker $(HOST_XSH_ENV) $(XSHT) test --jobs 1 --timeout 240s --exact-id $(TRUST_DIRECT_PROOF)

test-firecracker: test-firecracker-proof
	$(HOST_XSH_ENV) $(XSHT) test --jobs 1 --timeout 60s tests/system/firecracker_parent_death.xsh

# The same proof, with every boot a restore of one snapshot taken at the
# guest's readiness barrier, and the witness that two restores share nothing.
test-firecracker-restore: need-xsh firecracker-fetch
	LAPUTA_VM_BACKEND=firecracker-restore $(HOST_XSH_ENV) $(XSHT) test --jobs 1 --timeout 240s --exact-id $(TRUST_DIRECT_PROOF)
	LAPUTA_VM_BACKEND=firecracker-restore $(HOST_XSH_ENV) $(XSHT) test --jobs 1 --timeout 240s --exact-id tests/system/trust_guest.xsh::firecracker_restores_share_no_writable_state_or_identity

# N concurrent cold boots, restores and evicted restores of the trust-journal
# preparation phase; needs LAPUTA_FC_DENSITY_OUT and an admitted bench leaf.
test-firecracker-density: need-xsh firecracker-fetch
	LAPUTA_VM_BACKEND=firecracker-restore $(HOST_XSH_ENV) $(XSHT) test --jobs 1 --timeout 1500s --exact-id tests/system/trust_guest.xsh::firecracker_restore_density

# The persistent barrier store: its unit tests, then two concurrent suites sharing
# one snapshot; run it through agent-admit with a leaf of at least 6G.
test-firecracker-persistent: need-xsh firecracker-fetch
	$(HOST_XSH_ENV) $(XSHT) test --jobs 4 --timeout 60s tests/system/firecracker_barrier.xsh
	LAPUTA_VM_BACKEND=firecracker-restore $(HOST_XSH_ENV) $(XSHT) test --jobs 1 --timeout 240s --exact-id tests/system/trust_guest.xsh::firecracker_persistent_barrier_is_reused_until_an_input_changes
	$(HOST_XSH_ENV) sh tests/system/firecracker_persistent.sh

# Paired, interleaved suite timings with and without the store; needs
# LAPUTA_FC_PERSIST_OUT and an admitted bench leaf, and sets the store itself.
bench-firecracker-persistent: need-xsh firecracker-fetch
	$(HOST_XSH_ENV) $(XSH) bench/firecracker_persistent.xsh -- --rounds "$(or $(LAPUTA_FC_PERSIST_ROUNDS),5)" --invocations "$(or $(LAPUTA_FC_PERSIST_INVOCATIONS),5)" --base "$(LAPUTA_FC_PERSIST_BASE)" "$(LAPUTA_FC_PERSIST_OUT)" "$(CURDIR)/.work/tmp/fc-persist-store"

test-system: need-xsh
	LAPUTA_TLS_FIXTURE_BIN="$(TLS_FIXTURE_BIN)" $(HOST_XSH_ENV) $(XSHT) test tests/system
	$(HOST_XSH_ENV) $(XSHT) test tests/integration

test-xinit: need-xsh
	umask 022 && $(HOST_XSH_ENV) $(XSHT) test --fail-fast xinit/tests

test-linux: need-xsh
	$(HOST_XSH_ENV) $(XSHT) test packages/linux/tests
	$(HOST_XSH_ENV) $(XSHT) test packages/linux-headers/tests

# xinfra has its own xsht-config.ini. Tests that need disposable hosts skip
# unless XINFRA_TEST_INVENTORY names them.
.PHONY: test-xinfra
test: test-xinfra
test-xinfra: need-xsh
	cd xinfra && $(HOST_XSH_ENV) $(XSHT) test

# The benchmark driver's own tests; they measure nothing.
test-bench: need-xsh
	$(HOST_XSH_ENV) $(XSHT) test tests/bench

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
need-xsh: need-host-xsh vmlib

need-host-xsh:
	@for tool in "$(XSH)" "$(XSHT)"; do \
	    command -v "$$tool" >/dev/null || { \
	        echo "no host XSH at $$tool: run \`make host-xsh\`, or build $(XSH_ROOT_ABS) with cargo build --release" >&2; exit 1; }; \
	done

# The cargo builds that remain are the mirror's and run in the `xsh-test` image of
# XSH_ROOT's Dockerfile.test. They are networked only while the image or the
# mirror's crates are missing. Each Dockerfile.test pins its own nightly and these
# builds run offline, so the tag names the Dockerfile's digest
# (seed/xsh_seed.xsh::xsh_seed_build_image derives the same tag).
SHA256 := $(if $(filter Darwin,$(HOST_OS)),shasum -a 256,sha256sum)
XSH_TEST_IMAGE := xsh-test:$(if $(wildcard $(XSH_ROOT_ABS)/Dockerfile.test),$(shell $(SHA256) "$(XSH_ROOT_ABS)/Dockerfile.test" | cut -c 1-16),missing-dockerfile)
XSH_SEED_SOURCE := $(CURDIR)/seed/xsh_seed.xsh
xsh_seed_const = $(or $(shell sed -n 's/^const $(1) = "\(.*\)"$$/\1/p' "$(XSH_SEED_SOURCE)"),$(error $(XSH_SEED_SOURCE) defines no const $(1)))
CARGO_REGISTRY := $(CURDIR)/.cache/cargo/registry
CARGO_GIT := $(CURDIR)/.cache/cargo/git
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

# Host tools: the published XSH release infra/asterinas/inputs.lock pins, as ci/xsh-release
# downloads it and checks it against ci/xsh-release.sums. xsh, xshi and xsht for the
# host land in .out/host/<host arch>/. A current install costs a stamp comparison;
# nothing compiles XSH, and no Rust or Docker is needed. Move the pin with
# `sh ci/xsh-release pin COMMIT`.
host-xsh:
	@case "$(HOST_OS)/$(HOST_ARCH)" in Linux/aarch64|Linux/x86_64|Darwin/aarch64) ;; \
	    *) echo "make host-xsh: unsupported host $(HOST_OS)/$(HOST_ARCH)" >&2; exit 1 ;; esac
	sh ci/xsh-release fetch "$(HOST_TOOLS_DIR)"

# vmlib/vm.xsh, vmlib/c_build.xsh and vmlib/confined_task.xsh, the pinned Buildlib modules that
# system/qemu.xsh, PM and the C recipes use. host-xsh installs them with the host tools; this
# target covers a host XSH built elsewhere, and a current install costs three digest comparisons.
vmlib:
	XSH="$(XSH)" sh ci/xsh-release vmlib

# The `xsh-test` image of XSH_ROOT's Dockerfile.test, built with Docker Buildx unless it
# exists: the toolchain and musl CRT objects every Linux build here links against. Each
# Dockerfile.test pins its own nightly and the builds run offline, so the tag names the
# Dockerfile's digest (seed/xsh_seed.xsh::xsh_seed_build_image derives the same tag, and
# builds with the same command).
xsh-test-image:
	@test -f "$(XSH_ROOT_ABS)/Dockerfile.test" || \
	    { echo "make xsh-test-image: XSH_ROOT=$(XSH_ROOT_ABS) is not an XSH checkout" >&2; exit 1; }
	@docker image inspect $(XSH_TEST_IMAGE) >/dev/null 2>&1 || docker buildx version >/dev/null 2>&1 || \
	    { echo "make xsh-test-image: building $(XSH_TEST_IMAGE) needs Docker Buildx (Ubuntu and Debian: apt-get install docker-buildx)" >&2; exit 1; }
	docker image inspect $(XSH_TEST_IMAGE) >/dev/null 2>&1 || \
	    docker buildx build --load --platform $(HOST_DOCKER_PLATFORM) --tag $(XSH_TEST_IMAGE) --file "$(XSH_ROOT_ABS)/Dockerfile.test" "$(XSH_ROOT_ABS)"

# The published xsh-test image XSH_ROOT's dev/images.lock names, tagged as the
# image `make xsh-test-image` would build, when its Dockerfile.test digest matches.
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
	@docker image inspect $(XSH_TEST_IMAGE) >/dev/null 2>&1 || \
	    { echo "make host-mirror: image $(XSH_TEST_IMAGE) is missing; run make xsh-test-pull (the published image) or make xsh-test-image (a local build)" >&2; exit 1; }
	mkdir -p "$(CARGO_GIT)" "$(MIRROR_CARGO_TARGET)" "$(HOST_TOOLS_DIR)"
	$(HOST_CARGO_BUILD) --env RUSTUP_TOOLCHAIN=$(MIRROR_TOOLCHAIN) \
	    --mount type=bind,src=$(CURDIR)/$(MIRROR),dst=/work,readonly \
	    --mount type=bind,src=$(MIRROR_CARGO_TARGET),dst=/target \
	    $(XSH_TEST_IMAGE) cargo build --locked --offline --release -j $(CARGO_JOBS) --target $(HOST_TRIPLE) $(MIRROR_BINS)
	$(HOST_CARGO_BUILD) --env RUSTUP_TOOLCHAIN=$(MIRROR_TOOLCHAIN) \
	    --mount type=bind,src=$(CURDIR)/$(TRUST_FIXTURE),dst=/work,readonly \
	    --mount type=bind,src=$(MIRROR_CARGO_TARGET),dst=/target \
	    $(XSH_TEST_IMAGE) cargo build --locked --offline --release -j $(CARGO_JOBS) --target $(HOST_TRIPLE) -p trust-fixture-server
	for bin in laputa-mirror trust-fixture-server; do \
	    install -m 755 "$(MIRROR_CARGO_TARGET)/$(HOST_TRIPLE)/release/$$bin" "$(HOST_TOOLS_DIR)/$$bin.tmp" && \
	    mv -f "$(HOST_TOOLS_DIR)/$$bin.tmp" "$(HOST_TOOLS_DIR)/$$bin" || exit 1; \
	done

# The seed under .out/seed/$(ARCH): by default the published XSH release XSH_COMMIT
# pins, downloaded and verified artifact by artifact; SEED_SOURCE=1 instead compiles
# XSH_ROOT offline in the published package-tools image, incremental through .out/xsh-target.
seed: need-host-xsh
	$(SEED) build $(SEED_ARGS) --jobs $(CARGO_JOBS)

# Offline proof that the seed runs in package-tools with --network none.
seed-smoke: need-xsh
	$(SEED) smoke $(SEED_ARGS)

# Package builds on the seed (seed/world.xsh). `plan` and `build` run PM in
# package-tools with --network none, the checkout and source cache read-only,
# and the artifact store at .out/artifacts/$(ARCH); the plan lands in
# .out/world/$(ARCH)/plan.json. Select PKGS="a b" (their closures), STOP=pre-linux
# (every package whose build closure does not need linux), or
# neither (every package). The store is the build cache: an unchanged rebuild
# reuses every artifact.
#
# `publish` builds the same selection, then publishes its artifacts from the host.
# `root` imports PKGS from the repository into a fresh store, then composes,
# inspects and runs that root in an offline container (.out/world/$(ARCH)/root/).
WORLD = $(HOST_XSH_ENV) $(XSH) seed/world_cli.xsh --
PKGS ?=
STOP ?=
JOBS ?= 4
REPO_URL ?= file://$(HOME)/.local/share/laputa/mirror
WORLD_SELECTION = $(foreach package,$(PKGS),--package $(package)) $(if $(STOP),--stop $(STOP))

plan: need-xsh
	$(WORLD) plan --arch $(ARCH) $(WORLD_SELECTION)

build: need-xsh
	$(WORLD) build --arch $(ARCH) --jobs $(JOBS) $(WORLD_SELECTION)

publish: need-xsh
	$(WORLD) publish --arch $(ARCH) --jobs $(JOBS) --repo "$(REPO_URL)" $(WORLD_SELECTION)

root: need-xsh
	$(REMOVE_DERIVED) .out/world/$(ARCH)/root
	$(WORLD) root --arch $(ARCH) --jobs $(JOBS) --repo "$(REPO_URL)" $(WORLD_SELECTION)

# Fetch every pinned upstream source the recipes use on ARCH (the LLVM seed
# included), sha256-verified into the content-addressed
# cache at $(SOURCE_CACHE)/sha256/<hash>, which `make mirror` serves, plus the
# seed inputs. Builds read that cache or LAPUTA_MIRROR and never contact
# upstream hosts.
SOURCE_CACHE ?= $(CURDIR)/.cache/sources
fetch: fetch-seed $(FETCH_HOST_MIRROR)
	$(HOST_XSH_ENV) LAPUTA_SOURCE_CACHE="$(SOURCE_CACHE)" $(XSH) pm.xsh -- sources fetch --repo . --all --target $(ARCH)-linux-musl

# Contacts no host: names every seed input and pinned source `make fetch` still
# has to get before this checkout builds without a network, and fails when
# there is one. The local mirror's own crates are not covered.
fetch-check: need-host-xsh
	@status=0; \
	$(SEED) check $(SEED_ARGS) || status=1; \
	$(HOST_XSH_ENV) LAPUTA_SOURCE_CACHE="$(SOURCE_CACHE)" $(XSH) pm.xsh -- sources fetch --check --repo . --all --target $(ARCH)-linux-musl || status=1; \
	exit $$status

# The mirror's crates for `make host-mirror`, in the image `fetch-seed` provides.
fetch-mirror: fetch-seed
	@$(MAKE) --no-print-directory mirror-crates

# Cargo fetches the mirror's git dependencies itself: the git in the xsh-test
# image of the XSH commit infra/asterinas/inputs.lock pins has no HTTPS
# transport.
mirror-crates:
	mkdir -p "$(CARGO_REGISTRY)" "$(CARGO_GIT)"
	$(HOST_CARGO_FETCH) --env CARGO_NET_GIT_FETCH_WITH_CLI=false --mount type=bind,src=$(CURDIR)/$(MIRROR),dst=/work,readonly $(XSH_TEST_IMAGE) cargo fetch --locked
	$(HOST_CARGO_FETCH) --env CARGO_NET_GIT_FETCH_WITH_CLI=false --mount type=bind,src=$(CURDIR)/$(TRUST_FIXTURE),dst=/work,readonly $(XSH_TEST_IMAGE) cargo fetch --locked

# The networked seed inputs: the xsh-test image (XSH's Dockerfile.test) and the
# published host-tools and package-tools images; for SEED_SOURCE=1 seed builds,
# also XSH's crates for XSH_ROOT's Cargo.lock in .cache/cargo.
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

# What the Workstation runs, keeps resident and installs, against the committed list
# (docs/EXECUTION-CENSUS.md). The guest boots a kernel built with exec tracing.
# PREVIOUS=REPORT rejects native additions and prints changes since that report.
census-workstation: need-xsh
	$(WORLD) build --arch $(ARCH) --jobs $(JOBS) --package linux-exec-trace
	$(LAPUTA_PROFILE_ENV) $(XSH_HOST) laputa.xsh -- build qemu-workstation
	$(HOST_XSH_ENV) $(XSH) qualification/execution-census/census.xsh -- $(if $(PREVIOUS),--previous "$(PREVIOUS)")

# Join, leave and rejoin Wi-Fi networks in the Workstation guest (docs/TINYLAND.md).
# The guest boots a kernel with simulated radios and gets an access point for them.
wifi-workstation: need-xsh
	$(WORLD) build --arch $(ARCH) --jobs $(JOBS) --package linux-hwsim --package wpa_supplicant-ap
	$(LAPUTA_PROFILE_ENV) $(XSH_HOST) laputa.xsh -- build qemu-workstation
	$(HOST_XSH_ENV) $(XSH) tests/integration/workstation_wifi.xsh

remote-workstation: need-xsh
	$(HOST_XSH_ENV) $(XSH) tests/integration/workstation_remote.xsh -- "$(WORKSTATION_ROOT)" "$(TINYLAND_ROOT)" "$(TEST_FONT)"

# Open terminals in the Workstation guest, page a manual page and a Git log there, and
# break pages in the browser (docs/TINYLAND.md). No profile has mandoc.
terminal-workstation: need-xsh
	$(WORLD) build --arch $(ARCH) --jobs $(JOBS) --package mandoc
	$(LAPUTA_PROFILE_ENV) $(XSH_HOST) laputa.xsh -- build qemu-workstation
	$(HOST_XSH_ENV) $(XSH) tests/integration/workstation_terminal.xsh

# Install Firecracker locally, build the pinned Asterinas PVH kernel, and boot
# a small serial smoke initramfs under KVM.
asterinas-setup: host-xsh
	$(HOST_XSH_ENV) $(XSH) infra/asterinas/setup.xsh

# Check the supported host and pinned input identities without changing files.
asterinas-preflight: host-xsh
	$(HOST_XSH_ENV) $(XSH) infra/asterinas/preflight.xsh

# Fetch pinned Asterinas, toolchain, Firecracker, XSH, seed, and package inputs.
asterinas-fetch: host-xsh
	$(HOST_XSH_ENV) $(XSH) infra/asterinas/fetch.xsh

# Build a PM runtime generation, ext2 root, initramfs, and immutable VM bundle.
asterinas-build: host-xsh
	$(HOST_XSH_ENV) $(XSH) infra/asterinas/viability.xsh -- build

# Boot the Laputa bundle under Asterinas in Firecracker and run guest checks.
asterinas-test: host-xsh
	$(HOST_XSH_ENV) $(XSH) infra/asterinas/viability.xsh -- test

# Boot the interactive Laputa xshi profile in Firecracker.
asterinas-boot: host-xsh
	$(HOST_XSH_ENV) $(XSH) infra/asterinas/viability.xsh -- boot

# Remove all checkout build outputs and fetched caches for a cold rebuild.
asterinas-clean: host-xsh
	$(HOST_XSH_ENV) $(XSH) infra/asterinas/clean.xsh

# Legacy alias for asterinas-test.
asterinas-viability: host-xsh
	$(HOST_XSH_ENV) $(XSH) infra/asterinas/viability.xsh -- test

# Legacy alias for asterinas-boot.
asterinas-shell: host-xsh
	$(HOST_XSH_ENV) $(XSH) infra/asterinas/viability.xsh -- boot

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
	$(CARGO) build -j $(CARGO_JOBS) --manifest-path "$(XSH_ROOT_ABS)/Cargo.toml" -p xsh -p xsht --bin xsh --bin xsht
	ln -sf xsh "$(XSH_NATIVE_BIN_DIR)/xshi"

# The full PM suite inside package-tools with the seed mounted, offline.
test-pm-docker: need-xsh
	$(SEED) smoke $(SEED_ARGS) tests/pm

update-checksums: need-xsh
	@printf '%s\n' $(PKGDIRS) | xargs -n 1 -P $(UPDATE_CHECKSUM_JOBS) sh -c 'pkg="$$1"; name="$${pkg#packages/}"; XSH_MODULE_PATH="$(CURDIR)" $(XSH) pm.xsh -- repo update-checksums --repo . "$$name"' sh

# The installer deploys the composed generation of INSTALLER_PROFILE: its
# root filesystem image and receipt come from that profile's build, and
# everything else the installed system needs comes from the profile overlay.
# x86_64 media offer both systems, and INSTALLER_CHOICE names the one a test
# installs.
# The installer's own root imports ARCH's installer roots from the local
# repository, so the image targets need `make publish` done for those roots; the QEMU proof builds the image, installs it, checks
# the grown filesystem, and boots the installed disk (KVM on x86_64).
INSTALLER_PROFILE ?= $(if $(filter aarch64,$(ARCH)),qemu-maintained,combined)
INSTALLER_CHOICE ?= $(if $(filter combined,$(INSTALLER_PROFILE)),desktop)
INSTALLER_ENV = LAPUTA_REPO_URL="$(REPO_URL)" LAPUTA_INSTALLER_PROFILE="$(INSTALLER_PROFILE)"
INSTALLER_QEMU_ARGS = $(if $(INSTALLER_CHOICE),-- --profile $(INSTALLER_CHOICE))

installer-profile: need-xsh
	$(LAPUTA_PROFILE_ENV) $(XSH_HOST) installer/build_profiles.xsh -- $(INSTALLER_PROFILE)

installer-image: need-xsh installer-profile
	$(HOST_XSH_ENV) $(INSTALLER_ENV) $(XSH_HOST) build-installer-common.xsh -- $(ARCH)

installer-census: need-xsh
	$(HOST_XSH_ENV) $(XSH_HOST) installer-census.xsh

installer-qemu-test: need-xsh installer-profile
	$(HOST_XSH_ENV) $(INSTALLER_ENV) LAPUTA_INSTALLER_ARCH=$(ARCH) $(XSH_HOST) installer-qemu-test.xsh $(INSTALLER_QEMU_ARGS)

# Its boots ask the installed root for answers, so it needs a profile whose image carries the boot probe.
installer-disk-test: override INSTALLER_PROFILE := $(INSTALLER_PROFILE:combined=qemu-tinyland-ghostty)
installer-disk-test: need-xsh installer-profile
	$(HOST_XSH_ENV) $(INSTALLER_ENV) LAPUTA_INSTALLER_ARCH=$(ARCH) $(XSH_HOST) installer-disk-test.xsh

# These two boot copies of the disk that installer-qemu-test left, so they take the profile it installed.
installer-generation-test installer-update-test: override INSTALLER_PROFILE := $(INSTALLER_PROFILE:combined=$(if $(filter server,$(INSTALLER_CHOICE)),qemu-maintained,qemu-workstation))
installer-generation-test: need-xsh
	$(HOST_XSH_ENV) $(INSTALLER_ENV) LAPUTA_INSTALLER_ARCH=$(ARCH) LAPUTA_SECOND_BUNDLE='$(SECOND_BUNDLE)' $(XSH_HOST) installer-generation-test.xsh

installer-update-test: need-xsh
	$(HOST_XSH_ENV) $(INSTALLER_ENV) LAPUTA_INSTALLER_ARCH=$(ARCH) $(XSH_HOST) installer-update-test.xsh

installer-qemu-manual: need-xsh installer-profile
	$(HOST_XSH_ENV) $(INSTALLER_ENV) $(XSH_HOST) installer-qemu-manual.xsh

# The mirror is a host tool; cargo must run inside mirror/ so its
# rust-toolchain.toml applies.
mirror-build:
	cd $(MIRROR) && $(CARGO) build -j $(CARGO_JOBS) --locked

# Local-only mirror on http://127.0.0.1:$(MIRROR_PORT): packages under
# MIRROR_DATA, persistent outside the checkout so published artifacts
# survive .out cleaning and reuse across checkouts and hosts, the fetched
# source cache served read-only at /sources/sha256/<hash>. No auth;
# loopback only.
MIRROR_PORT ?= 3000
MIRROR_DATA ?= $(HOME)/.local/share/laputa/mirror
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

# infra/mirror/pnpm.lock pins pnpm and its digest for each host.
mirror-frontend: need-host-xsh
	$(HOST_XSH_ENV) $(XSH) infra/mirror/fetch_pnpm.xsh -- infra/mirror/pnpm.lock "$(PNPM_ROOT)"
	cd $(MIRROR) && "$(abspath $(PNPM_ROOT))/bin/pnpm" install --frozen-lockfile
	cd $(MIRROR) && "$(abspath $(PNPM_ROOT))/bin/pnpm" run build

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
bench: vmlib
	@test -x "$(BENCH_XSH)" || { printf '%s\n' "preflight: missing verification xsh $(BENCH_XSH); set XSH_ROOT= to the XSH checkout with built verification binaries; affected: selected workloads; nothing ran" >&2; exit 1; }
	@BENCH_XSH_ROOT="$(BENCH_XSH_ROOT)" BENCH_XSH="$(BENCH_XSH)" BENCH_XSHT="$(BENCH_XSHT)" XSH_MODULE_PATH="$(CURDIR):$(BENCH_XSH_ROOT)/core" "$(BENCH_XSH)" bench/bench.xsh -- $(if $(filter 1,$(DRY_RUN)),dry,run) "$(TIER)" "$(WORKLOADS)" "$(AREAS)" "$(SKIP)" "$(FULL)" "$(BENCH_XSHT)"
bench-check: vmlib
	@test -x "$(BENCH_XSH)" || { printf '%s\n' "preflight: missing verification xsh $(BENCH_XSH); set XSH_ROOT= to the XSH checkout with built verification binaries; affected: selected workloads; nothing ran" >&2; exit 1; }
	@BENCH_XSH_ROOT="$(BENCH_XSH_ROOT)" BENCH_XSH="$(BENCH_XSH)" BENCH_XSHT="$(BENCH_XSHT)" XSH_MODULE_PATH="$(CURDIR):$(BENCH_XSH_ROOT)/core" "$(BENCH_XSH)" bench/bench.xsh -- check "$(TIER)" "$(WORKLOADS)" "$(AREAS)" "$(SKIP)" "$(FULL)" "$(BENCH_XSHT)"
bench-list:
	@test -x "$(BENCH_XSH)" || { printf '%s\n' "preflight: missing verification xsh $(BENCH_XSH); set XSH_ROOT= to the XSH checkout with built verification binaries; affected: registry; nothing ran" >&2; exit 1; }
	@BENCH_XSH_ROOT="$(BENCH_XSH_ROOT)" BENCH_XSH="$(BENCH_XSH)" BENCH_XSHT="$(BENCH_XSHT)" XSH_MODULE_PATH="$(CURDIR):$(BENCH_XSH_ROOT)/core" "$(BENCH_XSH)" bench/bench.xsh -- list "$(TIER)" "" "" "" "$(FULL)" "$(BENCH_XSHT)"

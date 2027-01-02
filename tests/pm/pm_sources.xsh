##! Behavior coverage for content-addressed URL sources, local-mirror resolution, and `pm sources fetch`.
use pm.sources
use pm.types
use pm.util

const sha256_of_empty = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

proc runner() [fs, process, env, error] -> Result[Path] {
  let configured = (e"XSH_HOST" ?? "").trim()

  return path.absolute(fp"{configured}")? when configured != ""

  process.which("xsh")?
}

pure url_package(url: Str, sha256: Str) -> types.Package {
  {
    dir: p"packages/demo",
    name: "demo",
    ver: "1.0",
    rel: "1",
    kind: types.Meta,
    deps: [],
    runtime_only_deps: [],
    proof_deps: [],
    mkdeps_host: [],
    mkdeps_target: [],
    upstream_sources: [
      {
        source: fp"{url}",
        kind: types.Auto,
        architectures: [
          "all",
        ],
        checksums: [
          {
            arch: "all",
            sha256,
          },
        ],
      },
    ],
    filetree: [],
    nostrip: false,
    source_mirror: false,
    architectures: [
      "aarch64",
      "x86_64",
    ],
  }
}

type DemoTarball = {path: Path, sha256: Str}

proc demo_tarball(ctx: TestContext, name: Str, text = "hello from the cache\n") -> Result[DemoTarball] {
  let tree = test.temp_dir(ctx, name: f"{name}-tree")?
  fp"{tree}/demo-1.0".mkdir()
  fp"{tree}/demo-1.0/hello.txt".write(text)
  let tarball = test.temp_path(ctx, name: f"{name}.tar.gz")
  archive.create(tarball, tree, [p"demo-1.0"], .Tar)
  {path: tarball, sha256: hash.sha256(tarball)?.hex()}
}

proc expect_stage_error(pkg: types.Package, src: Path, expected: List[Str]) {
  match sources.stage_package_sources(pkg, src) {
    Ok(_) => test.fail("staging unexpectedly succeeded")
    Err(problem) => {
      for text in expected {
        assert text in problem.message
      }
    }
  }
}

test test_repository_staging_excludes_build_and_harness_outputs [fs, net, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "repository-staging-scratch")?
  let source = fp"{root}/tool"
  fp"{source}/src".mkdir()
  fp"{source}/src/main.rs".write("fn main() {}\n")
  fp"{source}/.work/tmp".mkdir()
  fp"{source}/target/debug".mkdir()
  fp"{source}/target/debug/tool".write("stale executable\n")
  let c = linux.net_constants()
  let socket = linux.socket(c.AF_UNIX, c.SOCK_STREAM)?
  let socket_dir = unix.open_fd(fp"{source}/.work/tmp")?
  linux.bind(socket, {family: "unix", address: f"/proc/self/fd/{socket_dir}/test.sock"})
  unix.close_fd(socket_dir)
  unix.close_fd(socket)
  let dest = fp"{root}/staged"
  env ({XSH_PM_REPOSITORY_ROOT: root.display()}) {
    sources.stage_package_sources(url_package("repository/tool", "SKIP"), dest)
  }
  assert fp"{dest}/src/main.rs".read_text()? == "fn main() {}\n"
  assert ! fp"{dest}/.work".exists()?
  assert ! fp"{dest}/target".exists()?
}

test test_tar_strips_one_shared_directory_and_keeps_a_lone_file [fs, error] { |ctx|
  let nested = demo_tarball(ctx, "strip-nested")?
  assert sources.tar_source_strip_components(nested.path)? == 1

  let tree = test.temp_dir(ctx, name: "strip-lone-tree")?
  fp"{tree}/tool-x86_64".write("executable\n")
  let lone = test.temp_path(ctx, name: "strip-lone.tar.xz")
  archive.create(lone, tree, [p"tool-x86_64"], .Tar, compression: .Xz)
  assert sources.tar_source_strip_components(lone)? == 0
}

test test_url_source_stages_from_a_cache_hit_without_network [fs, net, env, error] { |ctx|
  let tarball = demo_tarball(ctx, "cache-hit")?
  let cache = test.temp_dir(ctx, name: "cache-hit-cache")?
  let entry = sources.source_cache_entry(cache, tarball.sha256)
  entry.parent.mkdir()
  tarball.path.copy(to: entry)
  let src = test.temp_dir(ctx, name: "cache-hit-src")?

  env ({LAPUTA_SOURCE_CACHE: cache.display(), LAPUTA_MIRROR: "", XSH_PM_TARGET_ARCH: "aarch64"}) {
    sources.stage_package_sources(url_package("https://upstream.invalid/demo-1.0.tar.gz", tarball.sha256), src)
  }

  assert fp"{src}/hello.txt".read_text()? == "hello from the cache\n"
}

test test_url_source_fills_the_cache_from_the_local_mirror [fs, net, env, error] { |ctx|
  let tarball = demo_tarball(ctx, "mirror-fill")?
  let mirror = test.temp_dir(ctx, name: "mirror-fill-mirror")?
  let served = fp"{mirror}/sources/sha256/{tarball.sha256}"
  served.parent.mkdir()
  tarball.path.copy(to: served)
  let cache = test.temp_dir(ctx, name: "mirror-fill-cache")?
  let src = test.temp_dir(ctx, name: "mirror-fill-src")?

  env ({LAPUTA_SOURCE_CACHE: cache.display(), LAPUTA_MIRROR: f"file://{mirror}/", XSH_PM_TARGET_ARCH: "aarch64"}) {
    sources.stage_package_sources(url_package("https://upstream.invalid/demo-1.0.tar.gz", tarball.sha256), src)
  }

  assert fp"{src}/hello.txt".read_text()? == "hello from the cache\n"
  assert hash.sha256(sources.source_cache_entry(cache, tarball.sha256))?.hex() == tarball.sha256
}

test test_missing_url_source_without_a_mirror_says_to_run_make_fetch [fs, net, env, error] { |ctx|
  let cache = test.temp_dir(ctx, name: "missing-cache")?
  let src = test.temp_dir(ctx, name: "missing-src")?

  env ({LAPUTA_SOURCE_CACHE: cache.display(), LAPUTA_MIRROR: "", XSH_PM_TARGET_ARCH: "aarch64"}) {
    expect_stage_error(
      url_package("https://upstream.invalid/demo-1.0.tar.gz", sha256_of_empty),
      src,
      ["https://upstream.invalid/demo-1.0.tar.gz", sha256_of_empty, "is not in the source cache", "make fetch"],
    )
  }

  assert sources.source_cache_entry(cache, sha256_of_empty).exists()? == false
}

test test_unreachable_http_mirror_is_asked_by_content_address [fs, net, env, error] { |ctx|
  let cache = test.temp_dir(ctx, name: "unreachable-cache")?
  let src = test.temp_dir(ctx, name: "unreachable-src")?

  env ({LAPUTA_SOURCE_CACHE: cache.display(), LAPUTA_MIRROR: "http://127.0.0.1:9", XSH_PM_TARGET_ARCH: "aarch64"}) {
    expect_stage_error(
      url_package("https://upstream.invalid/demo-1.0.tar.gz", sha256_of_empty),
      src,
      [f"http://127.0.0.1:9/sources/sha256/{sha256_of_empty}", "make fetch"],
    )
  }

  assert sources.source_cache_entry(cache, sha256_of_empty).exists()? == false
}

test test_mirror_bytes_with_the_wrong_sha256_never_enter_the_cache [fs, net, env, error] { |ctx|
  let tarball = demo_tarball(ctx, "mirror-mismatch")?
  let mirror = test.temp_dir(ctx, name: "mirror-mismatch-mirror")?
  let served = fp"{mirror}/sources/sha256/{sha256_of_empty}"
  served.parent.mkdir()
  tarball.path.copy(to: served)
  let cache = test.temp_dir(ctx, name: "mirror-mismatch-cache")?
  let src = test.temp_dir(ctx, name: "mirror-mismatch-src")?

  env ({LAPUTA_SOURCE_CACHE: cache.display(), LAPUTA_MIRROR: f"file://{mirror}", XSH_PM_TARGET_ARCH: "aarch64"}) {
    expect_stage_error(
      url_package("https://upstream.invalid/demo-1.0.tar.gz", sha256_of_empty),
      src,
      [f"expected sha256 {sha256_of_empty}, got {tarball.sha256}"],
    )
  }

  assert sources.source_cache_entry(cache, sha256_of_empty).exists()? == false
}

test test_corrupt_cache_entry_fails_checksum_verification [fs, net, env, error] { |ctx|
  let pinned = demo_tarball(ctx, "corrupt-pinned")?
  let impostor = demo_tarball(ctx, "corrupt-impostor", "other bytes\n")?
  let cache = test.temp_dir(ctx, name: "corrupt-entry-cache")?
  let entry = sources.source_cache_entry(cache, pinned.sha256)
  entry.parent.mkdir()
  impostor.path.copy(to: entry)
  let src = test.temp_dir(ctx, name: "corrupt-entry-src")?

  env ({LAPUTA_SOURCE_CACHE: cache.display(), LAPUTA_MIRROR: "", XSH_PM_TARGET_ARCH: "aarch64"}) {
    expect_stage_error(
      url_package("https://upstream.invalid/demo-1.0.tar.gz", pinned.sha256),
      src,
      [f"expected {pinned.sha256}"],
    )
  }

  assert (fs.children(src)? |> count()) == 0
}

test test_url_sources_must_pin_a_sha256 [error] {
  match sources.pinned_url_sha256("demo", "https://upstream.invalid/demo.tar.gz", "SKIP") {
    Ok(_) => test.fail("SKIP unexpectedly pinned a URL source")
    Err(problem) => assert "SKIP is only for repository-local sources" in problem.message
  }

  match sources.pinned_url_sha256("demo", "https://upstream.invalid/demo.tar.gz", "ABC") {
    Ok(_) => test.fail("a malformed sha256 unexpectedly pinned a URL source")
    Err(problem) => assert "malformed sha256" in problem.message
  }

  assert sources.mirror_source_url("http://127.0.0.1:3000/", "abc") == "http://127.0.0.1:3000/sources/sha256/abc"
}

test test_source_placeholders_expand_only_as_whole_words [error] {
  let pkg = {...url_package("", sha256_of_empty), name: "tailscale", ver: "1.96.4"}

  assert util.expand_source("https://h/tailscale_VERSION_GOARCH.tgz", pkg, "aarch64", "aarch64") == "https://h/tailscale_1.96.4_arm64.tgz"
  assert util.expand_source("https://h/vMAJOR.MINOR/x-VERSION-ARCH.tar.xz", pkg, "x86_64", "x86_64") == "https://h/v1.96/x-1.96.4-x86_64.tar.xz"
  assert util.expand_source("TARGET_ARCH BUILD_ARCH TARGET_TRIPLE", pkg, "x86_64", "aarch64") == "x86_64 aarch64 x86_64-linux-musl"
  assert util.expand_source("PATCHES/SEARCH/ARCHIVE/PACKAGES", pkg, "aarch64", "aarch64") == "PATCHES/SEARCH/ARCHIVE/PACKAGES"
  assert util.expand_source("PATCH-PACKAGE", pkg, "aarch64", "aarch64") == "4-tailscale"
  test.eq(util.expand_source("VERSION", {...pkg, ver: "ARCH"}, "aarch64", "aarch64"), "ARCH")
}

test test_local_repositories_are_loopback_or_file_trees [error] {
  assert util.is_local_repo_url("http://127.0.0.1:3000")
  assert util.is_local_repo_url("http://localhost:3000/")
  assert util.is_local_repo_url("file:///srv/repo")
  assert ! util.is_local_repo_url("https://127.0.0.1:3000")
  assert ! util.is_local_repo_url("http://127.0.0.1.example.test")
  assert ! util.is_local_repo_url("https://packages.example.test")
}

proc fetch_repository(ctx: TestContext, sources_text: Str) -> Result[Path] {
  let root = test.temp_dir(ctx, name: "fetch-repository")?
  let recipe = fp"{root}/packages/fetchdemo/PKGBUILD.xsh"
  recipe.parent.mkdir()
  recipe.write(
    f"""##! Fetch fixture metapackage.
## Package name.
export let name = "fetchdemo"
## Package kind.
export let package_kind = "meta"
## Package version.
export let ver = "1.0"
## Package release.
export let rel = "1"
## Runtime dependencies.
export let deps = []
## Build-host dependencies.
export let mkdeps_host = []
## Pinned sources.
export let upstream_sources = [{sources_text}]
## No payload.
export let filetree = []
""",
  )
  root
}

pure fetch_source_record(url: Str, sha256: Str) -> Str {
  f"""{{source: p"{url}", kind: "file", architectures: ["all"], checksums: [{{arch: "all", sha256: "{sha256}"}}]}},"""
}

test test_sources_fetch_caches_pins_and_reports_dead_and_mismatched_urls [fs, process, env, error] { |ctx|
  let upstream = test.temp_dir(ctx, name: "fetch-upstream")?
  fp"{upstream}/good-1.0.txt".write("good bytes\n")
  fp"{upstream}/changed.txt".write("bytes that changed upstream\n")
  let good_sha256 = hash.sha256(fp"{upstream}/good-1.0.txt")?.hex()
  let repository = fetch_repository(
    ctx,
    [
      fetch_source_record(f"file://{upstream}/good-VERSION.txt", good_sha256),
      fetch_source_record(f"file://{upstream}/gone.txt", "1111111111111111111111111111111111111111111111111111111111111111"),
      fetch_source_record(f"file://{upstream}/changed.txt", sha256_of_empty),
      fetch_source_record("files/local.txt", "SKIP"),
    ].join(" "),
  )?
  let cache = test.temp_dir(ctx, name: "fetch-cache")?
  let xsh = runner()?
  let modules = path.absolute(p".")?
  let argv = ["sources", "fetch", "--repo", repository.display(), "--all", "--target", "aarch64-linux-musl"]

  let first = run.capture --text XSH_MODULE_PATH=$modules LAPUTA_SOURCE_CACHE=$cache $xsh pm.xsh -- @argv
  assert first.status.ok == false
  assert "fetched" in first.stderr
  assert "dead fetchdemo" in first.stderr
  assert "gone.txt: missing file" in first.stderr
  assert f"mismatch fetchdemo: file://{upstream}/changed.txt: expected sha256 {sha256_of_empty}" in first.stderr
  assert "0 cached" in first.stdout
  assert "1 fetched" in first.stdout
  assert "2 failed" in first.stdout
  assert sources.source_cache_entry(cache, good_sha256).read_text()? == "good bytes\n"
  assert sources.source_cache_entry(cache, sha256_of_empty).exists()? == false

  let second = run.capture --text XSH_MODULE_PATH=$modules LAPUTA_SOURCE_CACHE=$cache $xsh pm.xsh -- sources fetch \
    --repo $repository fetchdemo
  assert "1 cached" in second.stdout
  assert "0 fetched" in second.stdout
}

test test_repo_checksum_reads_upstream_and_caches_the_new_pin [fs, process, env, error] { |ctx|
  let upstream = test.temp_dir(ctx, name: "checksum-upstream")?
  fp"{upstream}/new-1.0.txt".write("new upstream bytes\n")
  let new_sha256 = hash.sha256(fp"{upstream}/new-1.0.txt")?.hex()
  let repository = fetch_source_record(f"file://{upstream}/new-VERSION.txt", sha256_of_empty) |> fetch_repository(ctx, _)?
  let cache = test.temp_dir(ctx, name: "checksum-cache")?
  let xsh = runner()?
  let modules = path.absolute(p".")?

  let cwd = test.temp_dir(ctx, name: "checksum-cwd")?
  let entrypoint = fp"{modules}/pm.xsh"
  var output = ""

  cd (cwd) {
    output = run.text XSH_MODULE_PATH=$modules LAPUTA_SOURCE_CACHE=$cache XSH_PM_TARGET_ARCH=aarch64 $xsh $entrypoint \
      -- repo checksum --repo $repository fetchdemo
  }

  assert output.trim() == f"fetchdemo {new_sha256}"
  assert sources.source_cache_entry(cache, new_sha256).read_text()? == "new upstream bytes\n"
  assert (fs.children(cwd)? |> count()) == 0
}

pure crate_set_lock(crates: List[sources.LockedCrate]) -> Str {
  var lines = [
    "# This file is automatically @generated by Cargo.",
    "version = 4",
    "",
    "[[package]]",
    "name = \"workspace-member\"",
    "version = \"0.1.0\"",
    "dependencies = [",
    " \"demo_crate\",",
    "]",
  ]

  for item in crates {
    lines += [
      "",
      "[[package]]",
      f"name = \"{item.name}\"",
      f"version = \"{item.version}\"",
      f"source = \"{item.source}\"",
      f"checksum = \"{item.checksum}\"",
      "dependencies = [",
      " \"libc\",",
      "]",
    ]
  }

  lines.join("\n") + "\n"
}

type DemoCrate = {item: sources.LockedCrate, path: Path}

proc demo_crate(ctx: TestContext, name: Str, version: Str) -> Result[DemoCrate] {
  let tree = test.temp_dir(ctx, name: f"{name}-crate-tree")?
  fp"{tree}/{name}-{version}/src".mkdir()
  fp"{tree}/{name}-{version}/Cargo.toml".write(f"[package]\nname = \"{name}\"\nversion = \"{version}\"\n")
  fp"{tree}/{name}-{version}/src/lib.rs".write("")
  let tarball = test.temp_path(ctx, name: f"{name}-{version}.tar.gz")
  archive.create(tarball, tree, [fp"{name}-{version}"], .Tar)
  {item: {name, version, checksum: hash.sha256(tarball)?.hex(), source: "registry+https://github.com/rust-lang/crates.io-index"}, path: tarball}
}

proc cache_file(cache: Path, file: Path) -> Result[Str] {
  let sha256 = hash.sha256(file)?.hex()
  let entry = sources.source_cache_entry(cache, sha256)
  entry.parent.mkdir()
  file.copy(to: entry, overwrite: true)
  sha256
}

pure crate_set_package(lock_url: Str, lock_sha256: Str) -> types.Package {
  let base = url_package(lock_url, lock_sha256)
  {
    ...base,
    upstream_sources: [
      {
        source: fp"{lock_url} => vendor",
        kind: types.CargoVendor,
        architectures: [
          "all",
        ],
        checksums: [
          {
            arch: "all",
            sha256: lock_sha256,
          },
        ],
      },
    ],
  }
}

test test_fixture_cargo_config_matches_repository [fs, error] {
  assert p"tests/pm/fixtures/trust-server/.cargo/config.toml".read_text()? == p".cargo/config.toml".read_text()?
}

test test_cargo_lock_names_its_crates_io_crate_set [fs, error] { |ctx|
  let crates = [
    {
      name: "demo_crate",
      version: "0.1.0",
      checksum: "1111111111111111111111111111111111111111111111111111111111111111",
      source: "registry+https://github.com/rust-lang/crates.io-index",
    },
    {
      name: "zstd-sys",
      version: "2.0.15+zstd.1.5.7",
      checksum: "2222222222222222222222222222222222222222222222222222222222222222",
      source: "sparse+https://crates.17166969.xyz/current/registry/",
    },
  ]
  let lockfile = test.temp_path(ctx, name: "Cargo.lock")
  lockfile.write(crate_set_lock(crates))

  assert sources.cargo_lock_crates(lockfile)? == crates
  assert sources.crate_download_url(crates[1]) == "https://crates-blobs.17166969.xyz/blobs/2222222222222222222222222222222222222222222222222222222222222222.crate"
}

test test_cargo_lock_rejects_crates_without_a_content_address [fs, error] { |ctx|
  let lockfile = test.temp_path(ctx, name: "Cargo.lock")
  lockfile.write(
    """version = 4

[[package]]
name = "forked"
version = "0.1.0"
source = "git+https://example.invalid/forked?rev=abc#abc"
""",
  )

  match sources.cargo_lock_crates(lockfile) {
    Ok(_) => test.fail("a git dependency was accepted as a vendored crate")
    Err(problem) => assert "forked 0.1.0 comes from git+https://example.invalid/forked" in problem.message
  }

  lockfile.write(
    """[[package]]
name = "other"
version = "1.0.0"
source = "sparse+https://example.invalid/registry/"
checksum = "1111111111111111111111111111111111111111111111111111111111111111"
""",
  )
  match sources.cargo_lock_crates(lockfile) {
    Ok(_) => test.fail("an unknown registry was accepted")
    Err(problem) => assert "only crates.io crates can be vendored" in problem.message
  }

  lockfile.write(
    """[[package]]
name = "old"
version = "0.1.0"
source = "registry+https://github.com/rust-lang/crates.io-index"
""",
  )

  match sources.cargo_lock_crates(lockfile) {
    Ok(_) => test.fail("a crate without a checksum was accepted")
    Err(problem) => assert "old 0.1.0 has no sha256 checksum" in problem.message
  }
}

test test_cargo_vendor_source_stages_cached_crates_as_a_directory_source [fs, net, process, env, error] { |ctx|
  let crate_file = demo_crate(ctx, "demo_crate", "0.1.0")?
  let owned_demo = demo_crate(ctx, "owned_crate", "1.0.0")?
  let owned_crate = {...owned_demo, item.source: "sparse+https://crates.17166969.xyz/current/registry/"}
  let cache = test.temp_dir(ctx, name: "crate-set-cache")?
  let lockfile = test.temp_path(ctx, name: "Cargo.lock")
  lockfile.write(crate_set_lock([crate_file.item, owned_crate.item]))
  let lock_sha256 = cache_file(cache, lockfile)?
  let src = test.temp_dir(ctx, name: "crate-set-src")?
  let pkg = crate_set_package("https://upstream.invalid/Cargo.lock", lock_sha256)

  env ({LAPUTA_SOURCE_CACHE: cache.display(), LAPUTA_MIRROR: "", XSH_PM_TARGET_ARCH: "aarch64"}) {
    expect_stage_error(pkg, src, [sources.crate_download_url(crate_file.item), "make fetch"])
  }

  assert (fs.children(src)? |> count()) == 0
  assert cache_file(cache, crate_file.path)? == crate_file.item.checksum
  let items = sources.cargo_crate_listing(cache, [pkg], "aarch64")?.items
  assert {sha256: owned_crate.item.checksum, urls: [f"https://crates-blobs.17166969.xyz/blobs/{owned_crate.item.checksum}.crate"], packages: ["demo"]} in items
  let owned_entry = sources.source_cache_entry(cache, owned_crate.item.checksum)
  crate_file.path.copy(to: owned_entry)
  env ({LAPUTA_SOURCE_CACHE: cache.display(), LAPUTA_MIRROR: "", XSH_PM_TARGET_ARCH: "aarch64"}) {
    expect_stage_error(pkg, src, [f"expected {owned_crate.item.checksum}"])
  }
  assert (fs.children(src)? |> count()) == 0
  assert cache_file(cache, owned_crate.path)? == owned_crate.item.checksum

  env ({LAPUTA_SOURCE_CACHE: cache.display(), LAPUTA_MIRROR: "", XSH_PM_TARGET_ARCH: "aarch64"}) {
    sources.stage_package_sources(pkg, src)
  }

  let vendored = fp"{src}/vendor/demo_crate-0.1.0"
  assert "name = \"demo_crate\"" in fp"{vendored}/Cargo.toml".read_text()?
  let marker = fp"{vendored}/.cargo-checksum.json".read_text()?
  assert json.decode(marker)? == json.decode(f"""{{"files": {{}}, "package": "{crate_file.item.checksum}"}}""")?
  let owned = fp"{src}/vendor/owned_crate-1.0.0"
  assert "name = \"owned_crate\"" in fp"{owned}/Cargo.toml".read_text()?
  assert json.decode(fp"{owned}/.cargo-checksum.json".read_text()?)? == json.decode(f"""{{"files": {{}}, "package": "{owned_crate.item.checksum}"}}""")?
  fp"{src}/Cargo.toml".write("[package]\nname = \"consumer\"\nversion = \"0.1.0\"\nedition = \"2021\"\n[dependencies]\nowned_crate = { version = \"1.0.0\", registry = \"mycrates\" }\n")
  fp"{src}/src".mkdir()
  fp"{src}/src/lib.rs".write("")
  fp"{src}/Cargo.lock".write(f"""version = 4

[[package]]
name = "consumer"
version = "0.1.0"
dependencies = ["owned_crate"]

[[package]]
name = "owned_crate"
version = "1.0.0"
source = "{owned_crate.item.source}"
checksum = "{owned_crate.item.checksum}"
""")
  let cargo = if let Ok(found) = process.which("cargo") {
    found
  } else {
    test.skip("cargo is unavailable to read the vendored lockfile")
    return
  }
  let cargo_home = test.temp_dir(ctx, name: "registry-empty-cargo-home")?
  let vendor_config = f"source.vendored-sources.directory=\"{src}/vendor\""
  let output = run.text CARGO_HOME=$cargo_home $cargo "metadata" "--offline" "--locked" "--format-version" "1" \
    "--manifest-path" fp"{src}/Cargo.toml" "--config" "registries.mycrates.index=\"sparse+https://crates.17166969.xyz/current/registry/\"" \
    "--config" "source.laputa-registry.registry=\"sparse+https://crates.17166969.xyz/current/registry/\"" \
    "--config" "source.laputa-registry.replace-with=\"vendored-sources\"" "--config" $vendor_config
  assert "owned_crate" in output
}

test test_owned_crate_download_verifies_checksum [fs, net, error] { |ctx|
  let crate_file = demo_crate(ctx, "owned_download", "1.0.0")?
  let other = demo_crate(ctx, "impostor", "1.0.0")?
  let cache = test.temp_dir(ctx, name: "owned-download-cache")?
  match sources.fill_source_cache_entry(cache, crate_file.item.checksum, f"file://{other.path}")? {
    sources.Mismatch(_) => {}
    else => test.fail("a mismatched archive was accepted")
  }
  assert ! sources.source_cache_entry(cache, crate_file.item.checksum).exists()?
  match sources.fill_source_cache_entry(cache, crate_file.item.checksum, f"file://{crate_file.path}")? {
    sources.Fetched(_) => {}
    else => test.fail("the matching archive was not fetched")
  }
  assert hash.sha256(sources.source_cache_entry(cache, crate_file.item.checksum))?.hex() == crate_file.item.checksum
}

test test_sources_fetch_reads_the_cached_lockfile_for_its_crates [fs, process, env, error] { |ctx|
  let crate_file = demo_crate(ctx, "demo_crate", "0.1.0")?
  let upstream = test.temp_dir(ctx, name: "crate-set-upstream")?
  fp"{upstream}/Cargo.lock".write(crate_set_lock([crate_file.item]))
  let lock_sha256 = hash.sha256(fp"{upstream}/Cargo.lock")?.hex()
  let repository = fetch_repository(
    ctx,
    f"""{{source: p"file://{upstream}/Cargo.lock => vendor", kind: "cargo-vendor", architectures: ["all"], checksums: [{{arch: "all", sha256: "{lock_sha256}"}}]}},""",
  )?
  let cache = test.temp_dir(ctx, name: "crate-set-fetch-cache")?
  let _ = cache_file(cache, crate_file.path)?
  let xsh = runner()?
  let modules = path.absolute(p".")?

  let output = run.text XSH_MODULE_PATH=$modules LAPUTA_SOURCE_CACHE=$cache $xsh pm.xsh -- sources fetch --repo \
    $repository --all --target aarch64-linux-musl

  assert "0 cached 1 fetched" in output
  assert "1 cached 0 fetched" in output
  assert sources.source_cache_entry(cache, lock_sha256).exists()?
}

test test_sources_fetch_reads_an_in_tree_lockfile_from_the_repository [fs, process, env, error] { |ctx|
  let crate_file = demo_crate(ctx, "demo_crate", "0.1.0")?
  let repository = fetch_repository(
    ctx,
    """{source: p"repository/tool/Cargo.lock => vendor", kind: "cargo-vendor", architectures: ["all"], checksums: [{arch: "all", sha256: "SKIP"}]},""",
  )?
  let lock = fp"{repository}/tool/Cargo.lock"
  lock.parent.mkdir()
  lock.write(crate_set_lock([crate_file.item]))
  let cache = test.temp_dir(ctx, name: "in-tree-lock-fetch-cache")?
  let _ = cache_file(cache, crate_file.path)?
  let xsh = runner()?
  let modules = path.absolute(p".")?

  let output = run.text XSH_MODULE_PATH=$modules LAPUTA_SOURCE_CACHE=$cache $xsh pm.xsh -- sources fetch --repo \
    $repository --all --target aarch64-linux-musl

  assert "1 cached 0 fetched" in output
}

test test_sources_check_names_what_a_build_without_network_would_miss [fs, process, env, error] { |ctx|
  let crate_file = demo_crate(ctx, "demo_crate", "0.1.0")?
  let upstream = test.temp_dir(ctx, name: "check-upstream")?
  let good = fp"{upstream}/good-1.0.txt"
  good.write("good bytes\n")
  fp"{upstream}/Cargo.lock".write(crate_set_lock([crate_file.item]))
  let lock_sha256 = hash.sha256(fp"{upstream}/Cargo.lock")?.hex()
  let absent = "1111111111111111111111111111111111111111111111111111111111111111"
  let repository = fetch_repository(
    ctx,
    [
      fetch_source_record(f"file://{good}", hash.sha256(good)?.hex()),
      fetch_source_record("https://upstream.invalid/absent.txt", absent),
      f"""{{source: p"file://{upstream}/Cargo.lock => vendor", kind: "cargo-vendor", architectures: ["all"], checksums: [{{arch: "all", sha256: "{lock_sha256}"}}]}},""",
    ].join(" "),
  )?
  let cache = test.temp_dir(ctx, name: "check-cache")?
  let xsh = runner()?
  let modules = path.absolute(p".")?
  let argv = ["sources", "fetch", "--check", "--repo", repository.display(), "--all", "--target", "aarch64-linux-musl"]

  # Nothing is stored: every source is named, and the crates of the absent lockfile can only be announced.
  let empty = run.capture --text XSH_MODULE_PATH=$modules LAPUTA_SOURCE_CACHE=$cache $xsh pm.xsh -- @argv
  assert ! empty.status.ok
  assert f"missing fetchdemo file://{good}" in empty.stdout
  assert "missing fetchdemo https://upstream.invalid/absent.txt" in empty.stdout
  assert f"unlisted fetchdemo: its crates, until file://{upstream}/Cargo.lock is stored" in empty.stdout
  assert "sources check 0 stored 3 missing 1 unlisted" in empty.stdout
  assert "make fetch" in empty.stderr
  assert (fs.children(cache)? |> count()) == 0

  let _ = cache_file(cache, good)?
  let _ = cache_file(cache, fp"{upstream}/Cargo.lock")?
  let partly = run.capture --text XSH_MODULE_PATH=$modules LAPUTA_SOURCE_CACHE=$cache $xsh pm.xsh -- @argv
  assert ! partly.status.ok
  assert f"missing fetchdemo {sources.crate_download_url(crate_file.item)}" in partly.stdout
  assert "unlisted fetchdemo" not in partly.stdout
  assert "sources check 2 stored 2 missing 0 unlisted" in partly.stdout

  let _ = cache_file(cache, crate_file.path)?
  sources.source_cache_entry(cache, absent).write("any bytes: an entry is checked when it is stored\n")
  let complete = run.capture --text XSH_MODULE_PATH=$modules LAPUTA_SOURCE_CACHE=$cache $xsh pm.xsh -- @argv
  assert complete.status.ok, complete.stderr
  assert "sources check 4 stored 0 missing 0 unlisted" in complete.stdout
}

proc git_source_preserves_locked_identity(ctx: TestContext, root_crate: Bool) {
  let revision = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let git_source = f"git+https://github.com/example/fork?rev={revision}#{revision}"
  let tree = test.temp_dir(ctx, name: "git-workspace-tree")?
  let checkout = fp"{tree}/fork-{revision}"
  let crate_root = if root_crate { checkout } else { fp"{checkout}/forked" }
  fp"{crate_root}/src".mkdir()
  if ! root_crate { fp"{checkout}/Cargo.toml".write("[workspace]\nmembers = [\"forked\"]\n") }
  let dependency = if root_crate { "[dependencies]\ncodec = { path = \"codecs/nested\" }\n" } else { "" }
  fp"{crate_root}/Cargo.toml".write("[package]\nname = \"forked\"\nversion = \"0.1.0\"\nedition = \"2021\"\n" + dependency)
  if root_crate {
    fp"{checkout}/codecs/nested/src".mkdir()
    fp"{checkout}/codecs/nested/Cargo.toml".write("[package]\nname = \"codec\"\nversion = \"0.1.0\"\nedition = \"2021\"\n")
    fp"{checkout}/codecs/nested/src/lib.rs".write("")
  }
  fp"{crate_root}/src/lib.rs".write("pub fn answer() -> u32 { 42 }\n")
  let tarball = test.temp_path(ctx, name: "git-workspace.tar.gz")
  archive.create(tarball, tree, [fp"fork-{revision}"], .Tar)
  let cache = test.temp_dir(ctx, name: "git-workspace-cache")?
  let archive_sha256 = cache_file(cache, tarball)?
  let lockfile = test.temp_path(ctx, name: "Cargo.lock")
  let nested = if root_crate { f"dependencies = [\"codec\"]\n\n[[package]]\nname = \"codec\"\nversion = \"0.1.0\"\nsource = \"{git_source}\"\n" } else { "" }
  lockfile.write(f"""version = 4

[[package]]
name = "consumer"
version = "0.1.0"
dependencies = ["forked"]

[[package]]
name = "forked"
version = "0.1.0"
source = "{git_source}"
{nested}
""")
  let lock_sha256 = cache_file(cache, lockfile)?
  let base = crate_set_package("https://upstream.invalid/Cargo.lock", lock_sha256)
  let git_archive: types.UpstreamSource = types.UpstreamSource(
    source: fp"https://github.com/example/fork/archive/{revision}.tar.gz => git-fork",
    kind: types.CargoGitWorkspace,
    architectures: ["all"],
    checksums: [{arch: "all", sha256: archive_sha256}],
  )
  let src = test.temp_dir(ctx, name: "git-workspace-src")?

  env ({LAPUTA_SOURCE_CACHE: cache.display(), LAPUTA_MIRROR: "", XSH_PM_TARGET_ARCH: "aarch64"}) {
    expect_stage_error(base, src, ["only crates.io crates can be vendored"])
    let wrong_revision = {...git_archive, source: p"https://github.com/example/fork/archive/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb.tar.gz => git-fork"}
    expect_stage_error({...base, upstream_sources: base.upstream_sources.push(wrong_revision)}, src, ["only crates.io crates can be vendored"])
    expect_stage_error({...base, upstream_sources: base.upstream_sources.push({...git_archive, architectures: ["x86_64"]})}, src, ["only crates.io crates can be vendored"])
    expect_stage_error({...base, upstream_sources: base.upstream_sources.push({...git_archive, checksums: [{arch: "all", sha256: "SKIP"}]})}, src, ["archive sha256"])
    sources.stage_package_sources({...base, upstream_sources: base.upstream_sources.push(git_archive)}, src)
  }

  fp"{src}/Cargo.toml".write(f"""[package]
name = "consumer"
version = "0.1.0"
edition = "2021"

[dependencies]
forked = {{ git = "https://github.com/example/fork", rev = "{revision}" }}
""")
  fp"{src}/src".mkdir()
  fp"{src}/src/lib.rs".write("pub fn answer() -> u32 { forked::answer() }\n")
  lockfile.copy(to: fp"{src}/Cargo.lock")
  let cargo = if let Ok(found) = process.which("cargo") {
    found
  } else {
    test.skip("cargo is unavailable to read the staged git workspace")
    return
  }
  let cargo_home = test.temp_dir(ctx, name: "git-workspace-empty-cargo-home")?
  let config = fp"{src}/git-fork/.cargo-source.toml"
  let output = run.text CARGO_HOME=$cargo_home $cargo "metadata" "--offline" "--locked" "--format-version" "1" \
    "--manifest-path" fp"{src}/Cargo.toml" "--config" $config
  let metadata = json.decode(output)?.require(Record)?
  let packages: List[Record] = metadata.get("packages")?.require()?
  let from_git: List[Record] = collect {
    for package in packages {
      let name: Str = package.get("name")?.require()?
      yield package when name == "forked" or name == "codec"
    }
  }
  let expected = if root_crate { 2 } else { 1 }
  assert from_git.len() == expected
  for package in from_git {
    let retained: Str = package.get("source")?.require()?
    assert retained == git_source
  }
  assert fp"{src}/Cargo.lock".read_text()? == lockfile.read_text()?
}

test test_git_workspace_source_preserves_the_locked_git_identity_offline [fs, net, process, env, error] { |ctx|
  git_source_preserves_locked_identity(ctx, false)
}

test test_git_root_crate_source_preserves_the_locked_git_identity_offline [fs, net, process, env, error] { |ctx|
  git_source_preserves_locked_identity(ctx, true)
}

test test_source_downloads_name_their_client_to_hosts_that_require_one [fs, net, process, env, time, error] { |ctx|
  let xsh = runner()?
  let modules = path.absolute(p".")?
  let root = test.temp_dir(ctx, name: "agent-download")?
  let port_file = fp"{root}/port"
  let server = spawn run XSH_MODULE_PATH=$modules $xsh p"tests/pm/fixtures/sources/agent_server.xsh" -- $port_file ?
  defer {
    let _ = process.kill(server.pid, signal: "KILL")
    let _ = process.wait_any([server])
  }
  var tries = 0
  while ! port_file.exists() or port_file.read_text()?.trim() == "" {
    assert tries < 100, "fixture HTTP server did not start"
    time.sleep(100ms)
    tries += 1
  }
  let port = port_file.read_text()?.trim()
  let dest = fp"{root}/source"
  assert util.download_file(f"http://127.0.0.1:{port}/source", dest)? == ""
  test.eq(dest.read_text()?, "payload\n")
}

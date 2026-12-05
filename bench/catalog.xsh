use pm.catalog
use pm.types

proc main() [fs, env, error] {
  let value = catalog.load_for_target(p".", types.X86_64LinuxMusl)?
  let names = catalog.package_names(value)
  let expected = p"bench/catalog-x86_64-musl.txt".read_lines()?
  let missing = [name for name in expected if name not in names]
  let extra = [name for name in names if name not in expected]
  fail f"catalog inventory mismatch: missing={missing.join(",")} extra={extra.join(",")}" when names != expected
  print f"validated {names.len()} packages including baselayout"
}

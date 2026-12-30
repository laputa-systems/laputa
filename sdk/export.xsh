##! Export a pinned static C sysroot and print its receipt.
use pm.types
use sdk.sysroot

if args.len() != 4 {
  eprint "usage: sdk/export.xsh MIRROR INDEX_SHA256 TARGET OUTPUT.tar.gz"
  exit 2
}
let receipt = sysroot.export_static_sdk(fp"{args[0]}", args[1], types.parse_target(args[2])?, fp"{args[3]}")?
print (json.encode(receipt)?)

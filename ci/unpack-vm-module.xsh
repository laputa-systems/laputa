##! Unpack the named modules from the Buildlib archive ARCHIVE into the new directory DEST, for ci/xsh-release.

use archive

if args.len() < 3 {
  eprint "usage: xsh ci/unpack-vm-module.xsh ARCHIVE DEST MODULE..."
  exit 2
}
archive.extract(fp"{args[0]}", fp"{args[1]}", .Zip, members: [fp"{name}" for name in args[2..]])

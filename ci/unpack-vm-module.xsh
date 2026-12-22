##! Unpack vm.xsh from the Buildlib archive ARCHIVE into the new directory DEST, for ci/xsh-release.

use archive

if args.len() != 2 {
  eprint "usage: xsh ci/unpack-vm-module.xsh ARCHIVE DEST"
  exit 2
}
archive.extract(fp"{args[0]}", fp"{args[1]}", .Zip, members: [p"vm.xsh"])?

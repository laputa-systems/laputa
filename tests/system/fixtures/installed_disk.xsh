##! A stand-in for `system.installed_disk` whose devices are ordinary files. An ESP is a directory, and so are the firmware's variables. A slot is a file whose first line names the directory under `roots`, beside it, that its filesystem holds. A file DEVICE.corrupt damages what is written to DEVICE, a file DEVICE.unflushed fails its flush, and a file DEVICE.unsound fails its filesystem check. The file `running` names the running slot. What the file `shipped` in the parent of a root lists came with its image, unless its contents say "changed".

use system.efi
use system.saved_files

const image_ns = 1700000000000000000

pure beside(device: Path, suffix: Str) -> Path {
  fp"{device}.{suffix}"
}

## The loader directory of the directory ESP.
export proc open_esp(esp: Path, options: List[Str]) [fs, process, error] -> Result[Path, Error] {
  fp"{esp}/EFI/BOOT"
}

## Nothing is mounted.
export proc close_esp(esp: Path) [process, error] -> Result[Unit, Error] {
  Ok()
}

## The directory `variables`, unless the test wrote `variables.absent`.
export proc open_variables() [fs, process, error] -> Result[Path, Error] {
  guard ! p"variables.absent".exists()? else { fail "the fake firmware offers no variables" }
  p"variables"
}

## Nothing is mounted.
export proc close_variables() [process, error] -> Result[Unit, Error] {
  Ok()
}

## The directory that the filesystem on the running slot stands for.
export proc open_root() [fs, process, error] -> Result[Path, Error] {
  open_slot(path.absolute(fp"{p"running".read_text()?.trim()}")?)
}

## Nothing is mounted.
export proc close_root() [process, error] -> Result[Unit, Error] {
  Ok()
}

## The one time that this stand-in gives the image's own files.
export proc changed_ns(file: Path) [fs, error] -> Result[Int, Error] {
  Ok(image_ns)
}

## What is below FOLDER, with the times and inode numbers a real root would have.
export proc root_entries(root: Path, folder: Path) [fs, error] -> Result[List[saved_files.RootEntry], Error] {
  let shipped = fp"{root.parent()}/shipped".read_lines()?
  collect {
    for file in saved_files.tree(folder)? {
      let kind = fs.stat(file)?.kind
      let name = file.strip_prefix(root)?
      let came = name.display() in shipped
      let kept = came and (kind != "file" or "changed" not in file.read_text()?)
      yield saved_files.RootEntry(path: name, kind:, changed_ns: if kept { image_ns } else { image_ns + 1 }, inode: if came { 11 } else { 12 })
    }
  }
}

## The directory that the filesystem on DEVICE stands for.
export proc open_slot(device: Path) [fs, process, error] -> Result[Path, Error] {
  let name = bytes.read_at(device, 0, 64)?.utf8()?.split("\n", maxsplit: 1)[0]
  fp"{device.parent()}/roots/{name}"
}

## Nothing is mounted.
export proc close_slot() [process, error] -> Result[Unit, Error] {
  Ok()
}

## What the file `free` says, or enough for any test.
export proc free_bytes(directory: Path) [fs, error] -> Result[Int, Error] {
  if p"free".exists()? { Ok(p"free".read_text()?.trim() as Int) } else { Ok(1GiB) }
}

## Fail when the test marked DEVICE unflushed, and damage DEVICE when the test asked for it.
export proc flush_device(device: Path) [fs, process, error] -> Result[Unit, Error] {
  guard ! beside(device, "unflushed").exists()? else { fail "the fake device lost its writes" }
  if beside(device, "corrupt").exists()? {
    let _ = bytes.write_at(device, 100, b"damage", create: false)?
  }
}

## Note that DEVICE was grown.
export proc grow_filesystem(device: Path) [fs, process, error] -> Result[Unit, Error] {
  beside(device, "grown").write("")
}

## Fail when the test marked DEVICE unsound.
export proc check_filesystem(device: Path) [fs, process, error] -> Result[Unit, Error] {
  guard ! beside(device, "unsound").exists()? else { fail "the fake filesystem is unsound" }
}

## The stub the test wrote into its working directory.
export proc running_stub() [fs, error] -> Result[efi.EfiStub, Error] {
  let file = p"stub.efi"
  efi.EfiStub(machine: efi.efi_image_machine(file.read_bytes()?)?, file:)
}

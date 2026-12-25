##! A stand-in for `system.installed_disk` whose devices are ordinary files. An ESP is a directory, and so are the firmware's variables. A slot is a file whose first line names the directory under `roots`, beside it, that its filesystem holds. A file DEVICE.corrupt damages what is written to DEVICE, a file DEVICE.unflushed fails its flush, and a file DEVICE.unsound fails its filesystem check.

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

## The directory that the filesystem on DEVICE stands for.
export proc open_slot(device: Path) [fs, process, error] -> Result[Path, Error] {
  let name = bytes.read_at(device, 0, 64)?.utf8()?.split("\n", maxsplit: 1)[0]
  fp"{device.parent()}/roots/{name}"
}

## Nothing is mounted.
export proc close_slot() [process, error] -> Result[Unit, Error] {
  Ok()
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
export proc running_stub() [fs, error] -> Result[Bytes, Error] {
  p"stub.efi".read_bytes()
}

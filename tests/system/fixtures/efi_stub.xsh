##! A PE image small enough for tests that the EFI bundle code accepts as its stub.

## A minimal PE32+ image like lld-link writes: headers in the first 1 KiB, one 512-byte .text section at 0x1000.
export proc fixture_stub(pe_machine: Int = 34404) [error] -> Result[Bytes, Error] {
  var stub = bytes.zero(1536)?
  stub = put(stub, 0, b"MZ")?
  stub = put(stub, 60, bytes.pack_le(64, 4)?)?
  stub = put(stub, 64, bytes.from_ints([80, 69, 0, 0])?)?
  stub = put(stub, 68, bytes.pack_le(pe_machine, 2)?)?
  stub = put(stub, 70, bytes.pack_le(1, 2)?)?
  stub = put(stub, 84, bytes.pack_le(240, 2)?)?
  stub = put(stub, 88, bytes.pack_le(523, 2)?)?
  stub = put(stub, 88 + 32, bytes.pack_le(4096, 4)?)?
  stub = put(stub, 88 + 36, bytes.pack_le(512, 4)?)?
  stub = put(stub, 88 + 56, bytes.pack_le(8192, 4)?)?
  stub = put(stub, 88 + 60, bytes.pack_le(1024, 4)?)?
  let text = 88 + 240
  stub = put(stub, text, b".text")?
  stub = put(stub, text + 8, bytes.pack_le(300, 4)?)?
  stub = put(stub, text + 12, bytes.pack_le(4096, 4)?)?
  stub = put(stub, text + 16, bytes.pack_le(512, 4)?)?
  stub = put(stub, text + 20, bytes.pack_le(1024, 4)?)?
  stub
}

## DATA with VALUE written over it at OFFSET.
export proc put(data: Bytes, offset: Int, value: Bytes) [error] -> Result[Bytes, Error] {
  bytes.concat([data[..offset], value, data[offset + value.len()..]])
}

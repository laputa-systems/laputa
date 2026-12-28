##! A device with a controllable revocation failure for the seat service test.

## The kind accepted by this fixture.
export enum Kind: Str { Input = "input" }

## The device retained by the service.
export type Device = {id: Int, path: Str, kind: Kind, fd: Int, opens: Int, granted: Bool}

## Accept the fixture's device name.
export pure kind(name: Str) -> Kind? {
  if name == "/dev/input/event0" { .Input } else { null }
}

## Open a descriptor to lend to the client.
export proc open(id: Int, name: Str) -> Result[Device, Error] {
  let root = e"SEAT_TEST_DIR" ?? ""
  let fd = unix.open_fd(fp"{root}/shown")?
  Ok(Device(id:, path: name, kind: .Input, fd:, opens: 1, granted: true))
}

## Fail until the test permits withdrawal.
export proc revoke(device: Device) -> Result[Device, Error] {
  return Ok(device) unless device.granted
  let root = e"SEAT_TEST_DIR" ?? ""
  let attempts = fp"{root}/attempts"
  let count = (attempts.read_text() ?? "0").parse_int()?
  attempts.write(f"{count + 1}")
  let event = unix.connect_stream(fp"{root}/events", 1s)?
  defer unix.close_fd(event)
  let stamp = time.monotonic()?
  let _ = unix.write_all_fd(event, bytes.concat([b"W", bytes.pack_le(stamp, 8)?]))?
  guard fp"{root}/allow".exists()? else { fail "withdrawal refused" }
  Ok({...device, granted: false})
}

## Return a previously withdrawn device.
export proc grant(device: Device) -> Result[Device, Error] {
  Ok(device)
}

## Retain failed withdrawals for retry.
export proc withdraw(devices: List[Device]) -> Result[List[Device], Error] {
  var pending: List[Device] = []
  for lent in devices {
    match revoke(lent) {
      Ok(_) => { unix.close_fd(lent.fd) }
      Err(_) => { pending += [lent] }
    }
  }
  Ok(pending)
}

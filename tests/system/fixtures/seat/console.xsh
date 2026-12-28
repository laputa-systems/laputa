##! A controlled virtual console for the seat service test.

## Enable virtual console tracking for this fixture.
export proc follows() -> Result[Bool, Error] {
  let root = e"SEAT_TEST_DIR" ?? ""
  let fd = unix.connect_stream(fp"{root}/events", 1s)?
  defer unix.close_fd(fd)
  let _ = unix.write_all_fd(fd, b"R\0\0\0\0\0\0\0\0")?
  Ok(true)
}

## Return the test's currently shown console.
export proc shown() -> Result[Int, Error] {
  let root = e"SEAT_TEST_DIR" ?? ""
  fp"{root}/shown".read_text()?.parse_int()
}

## Record the acquisition of the console.
export proc take(number: Int) {
  let root = e"SEAT_TEST_DIR" ?? ""
  fp"{root}/taken".write(f"{number}")
}

## Record the return of the console.
export proc give_back(number: Int) {
  let root = e"SEAT_TEST_DIR" ?? ""
  fp"{root}/returned".write(f"{number}")
}

## Accept a request to switch consoles.
export proc show(from: Int, to: Int) {
  let root = e"SEAT_TEST_DIR" ?? ""
  fp"{root}/requested".write(f"{from}:{to}")
}

## Record the kernel release acknowledgement.
export proc let_go(number: Int) {
  let root = e"SEAT_TEST_DIR" ?? ""
  fp"{root}/released".write(f"{number}")
  let fd = unix.connect_stream(fp"{root}/events", 1s)?
  defer unix.close_fd(fd)
  let _ = unix.write_all_fd(fd, b"L\0\0\0\0\0\0\0\0")?
}

## Record the kernel arrival acknowledgement.
export proc arrived(number: Int) {
  let root = e"SEAT_TEST_DIR" ?? ""
  fp"{root}/arrived".write(f"{number}")
}

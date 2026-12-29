##! Tinyland's default zero-gap layout and full-width monocle on the Workstation.
use guest.qemu-workstation-proof as desk

test workstation_requires_both_tiles_and_the_whole_monocle [error] {
  let output: desk.Output = {width: 1280, height: 800}
  let browser: desk.Window = {
    app_id: "chromium", id: 2, title: "page", workspace: 1, focused: true,
    visible: true, floating: false, x: 0, y: 28, width: 704, height: 772,
  }
  let terminal = {...browser, id: 1, app_id: "ghostty", focused: false, x: 704, width: 576}
  assert desk.workstation_tiles(output, browser, terminal)
  assert !desk.workstation_tiles(output, {...browser, width: 703}, {...terminal, x: 703, width: 577})
  assert !desk.workstation_tiles(output, browser, {...terminal, x: 703, width: 577})
  assert !desk.workstation_tiles(output, browser, {...terminal, x: 705, width: 575})
  assert !desk.workstation_tiles(output, browser, {...terminal, width: 575})
  assert !desk.workstation_tiles(output, browser, {...terminal, visible: false})
  assert !desk.workstation_tiles(output, {...browser, y: 29, height: 771}, terminal)
  assert !desk.workstation_tiles(output, browser, {...terminal, height: 771})
  assert !desk.workstation_tiles(output, browser, {...terminal, y: 27, height: 773})

  let hidden = {...terminal, visible: false}
  let full = {...browser, width: 1280}
  assert desk.workstation_monocle(output, full, hidden)
  assert !desk.workstation_monocle(output, full, terminal)
  assert !desk.workstation_monocle(output, browser, hidden)
  assert !desk.workstation_monocle(output, {...full, width: 1279}, hidden)
  assert !desk.workstation_monocle(output, {...full, width: 1281}, hidden)
  assert !desk.workstation_monocle(output, {...full, x: 1}, hidden)
  assert !desk.workstation_monocle(output, {...full, focused: false}, hidden)
  assert !desk.workstation_monocle(output, {...full, height: 773}, hidden)
  assert !desk.workstation_monocle(output, {...full, y: 0, height: 800}, hidden)
}

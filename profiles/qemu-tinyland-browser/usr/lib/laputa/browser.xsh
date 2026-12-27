#!/bin/xsh
##! The desktop's browser. Changing the browser changes the package root and this command, nothing else in the session.

# Chromium opens a finished download and its folder with the `xdg-open` that it finds first in PATH. A profile can bring one for the browser alone here.
const OPENERS = "/usr/lib/laputa/browser-bin"

# Chromium renders on the first render node it can open. A virtio GPU without 3D has a render node too, where Mesa can only fall back to software.
# Bit 0 of a virtio GPU's features is VIRTIO_GPU_F_VIRGL.
proc renders(node: Path) -> Result[Bool, Error] {
  for entry in fs.children(fp"/sys/class/drm/{node.name}/device")? {
    return fp"{entry.path}/features".read_text()?.starts_with("1") when entry.path.name.starts_with("virtio")
  }

  true
}

proc main(...argv: List[Str]) [fs, process, env, error] {
  let account = user.lookup("laputa")?
  let nodes = [node for node in g"/dev/dri/renderD*" |> sort]
  let capable = [node for node in nodes if renders(node)?]
  let graphics = if capable.is_empty() or capable[0] == nodes[0] {
    []
  } else {
    [f"--render-node-override={capable[0]}"]
  }
  unix.exec(process.command_argv(
    p"/usr/bin/chromium",
    ["chromium", "--ozone-platform=wayland", @graphics, f"--user-data-dir={account.home}/.config/browser", "--no-first-run", "--no-default-browser-check", @argv],
    env: {PATH: f"{OPENERS}:{env.get("PATH") ?? "/usr/bin"}"},
  ))
}

main(@args)

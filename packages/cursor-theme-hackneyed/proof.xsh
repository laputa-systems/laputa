##! Artifact proof for the pointer theme: every shape is found under the default theme and holds a usable 24 pixel picture.
use packages.cursor-theme-hackneyed.PKGBUILD as recipe
use pm.proof

const label = "proof-cursor-theme-hackneyed"
const size = 24
# 0xfffd0002, the kind of a part that is a picture.
const image_kind = 4294770690

# An Xcursor file is "Xcur", header length, version and count, then for each part its kind, size and offset. A picture
# repeats kind and size after its own header length, then has version, width, height, hotspot and delay before its pixels.
proc verify_shape(cursors: Path, name: Str) {
  let data = fp"{cursors}/{name}".read_bytes()?
  proof.ensure(data.starts_with(bytes.from_text("Xcur")), label, f"{name} is not an Xcursor file")
  let header = bytes.unpack_le(data, 4, 4)?
  let count = bytes.unpack_le(data, 4, 12)?
  var pictures = 0
  for index in range(count) {
    let entry = header + index * 12
    continue unless bytes.unpack_le(data, 4, entry)? == image_kind
    let at = bytes.unpack_le(data, 4, entry + 8)?
    let width = bytes.unpack_le(data, 4, at + 16)?
    let height = bytes.unpack_le(data, 4, at + 20)?
    proof.ensure(bytes.unpack_le(data, 4, entry + 4)? == size and width == size and height == size, label, f"{name} holds a picture that is not {size} pixels")
    proof.ensure(bytes.unpack_le(data, 4, at + 24)? < width and bytes.unpack_le(data, 4, at + 28)? < height, label, f"{name} points outside its picture")
    proof.ensure(at + 36 + width * height * 4 <= data.len(), label, f"{name} is cut short")
    pictures += 1
  }
  proof.ensure(pictures > 0, label, f"{name} holds no picture")
}

proc main(root = p"/rootfs") [fs, error] {
  proof.package_metadata(root, "cursor-theme-hackneyed")
  let cursors = fp"{root}/usr/share/icons/default/cursors"
  for shape in recipe.shapes {
    verify_shape(cursors, shape)
  }
  for entry in recipe.x11_names {
    verify_shape(cursors, entry.name)
    proof.ensure(fp"{cursors}/{entry.name}".readlink()? == fp"{entry.shape}", label, f"{entry.name} is not the shape {entry.shape}")
  }
  print f"cursor-theme-hackneyed ok: {recipe.shapes.len()} shapes, {recipe.x11_names.len()} X11 names"
}

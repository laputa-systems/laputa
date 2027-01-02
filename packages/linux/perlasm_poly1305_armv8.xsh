##! XSH port of Linux lib/crypto/arm64/poly1305-armv8.pl (void flavour).
use perlasm

## Generates poly1305-core.S from the pinned kernel's poly1305-armv8.pl source.
export proc generate(source_root: Path, out: Path) [fs, error] {
  let script = fp"{source_root}/lib/crypto/arm64/poly1305-armv8.pl"
  let text = script.read_text()?
  let blocks = perlasm.extract_heredocs(text)?
  guard blocks.len() == 2 else {
    return Err(perlasm.PerlasmError.Failed(kind: "perlasm-poly1305-armv8", message: f"expected 2 heredocs, found {blocks.len()}"))
  }
  var scalars: Map[Str] = {
    ctx: "x0",
    inp: "x1",
    len: "x2",
    padbit: "x3",
    mac: "x1",
    nonce: "x2",
    h0: "x4",
    h1: "x5",
    h2: "x6",
    r0: "x7",
    r1: "x8",
    s1: "x9",
    t0: "x10",
    t1: "x11",
    d0: "x12",
    d1: "x13",
    d2: "x14",
  }
  let arrays: Map[List[Str]] = {}
  var code = perlasm.interpolate(blocks[0], scalars, arrays)?
  scalars["R0"] = "v0.4s"
  scalars["R1"] = "v1.4s"
  scalars["S1"] = "v2.4s"
  scalars["R2"] = "v3.4s"
  scalars["S2"] = "v4.4s"
  scalars["R3"] = "v5.4s"
  scalars["S3"] = "v6.4s"
  scalars["R4"] = "v7.4s"
  scalars["S4"] = "v8.4s"
  for index in range(5) {
    scalars[f"IN01_{index}"] = f"v{9 + index}.2s"
    scalars[f"IN23_{index}"] = f"v{14 + index}.2s"
    scalars[f"ACC{index}"] = f"v{19 + index}.2d"
    scalars[f"H{index}"] = f"v{24 + index}.2s"
  }
  scalars["T0"] = "v29"
  scalars["T1"] = "v30"
  scalars["MASK"] = "v31"
  scalars["in2"] = "x16"
  scalars["zeros"] = "x17"
  scalars["is_base2_26"] = "x17"
  code += perlasm.interpolate(blocks[1], scalars, arrays)?

  let shrn = rx"""\b(shrn\s+v[0-9]+)\.[24]d"""
  let fmov = rx"""\b(fmov\s+)v([0-9]+)[^,]*,\s*x([0-9]+)"""
  let dup = rx"""\bdup\b"""
  let logic = rx"""\b(eor|and)"""
  let umlal = rx"""\bum(ul|la)l\b"""
  let umlal2 = rx"""\bum(ul|la)l2\b"""
  let store = rx"""\bst[1-4]\s+\{[^}]+\}\["""
  let suffix24 = rx"""\.[24]s"""
  let suffix16 = rx"""\.[248][sdh]"""
  let suffix4 = rx"""\.4s"""
  let suffix2 = rx"""\.2s"""
  let suffix_d = rx"""\.[24]d"""
  let narrow = rx"""\.[124]([sd])\["""
  let wreg = rx"""w#x([0-9]+)"""

  var lines: List[Str] = []
  for line in perlasm.split_perl_lines(code) {
    var current = line
    var done = false
    var replaced = perlasm.replace_first(current, shrn, r"""${1}.2s""")
    if replaced.matched {
      current = replaced.text
      done = true
    }
    if !done {
      replaced = perlasm.replace_first(current, fmov, r"""${1}d${2},x${3}""")
      if replaced.matched {
        current = replaced.text
        done = true
      }
    }
    if !done and dup.matches(current) {
      current = suffix24.replace(current, with: ".2d")
      done = true
    }
    if !done and logic.matches(current) {
      current = suffix16.replace(current, with: ".16b")
      done = true
    }
    if !done and umlal.matches(current) {
      current = suffix4.replace(current, with: ".2s")
      done = true
    }
    if !done and umlal2.matches(current) {
      current = suffix2.replace(current, with: ".4s")
      done = true
    }
    if !done and store.matches(current) {
      current = suffix_d.replace(current, with: ".s")
      done = true
    }
    current = perlasm.replace_first(current, narrow, r""".${1}[""").text
    current = wreg.replace(current, with: r"""w${1}""")
    lines += [current]
  }
  out.write_atomic(lines.join("\n") + "\n")
}

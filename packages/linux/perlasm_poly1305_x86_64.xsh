##! XSH port of Linux lib/crypto/x86/poly1305-x86_64-cryptogams.pl (kernel mode).
use perlasm

## Generates poly1305-x86_64-cryptogams.S from the pinned kernel Perl source.
export proc generate(source_root: Path, out: Path) [fs, error] {
  let script = fp"{source_root}/lib/crypto/x86/poly1305-x86_64-cryptogams.pl"
  let text = script.read_text()?
  let blocks = perlasm.extract_heredocs(text)?
  guard blocks.len() == 69 else {
    return Err(
      perlasm.PerlasmError.Failed(kind: "perlasm-poly1305-x86_64", message: f"expected 69 heredocs, found {blocks.len()}"),
    )
  }
  let arrays: Map[List[Str]] = {}
  var scalars: Map[Str] = {
    ctx: "%rdi",
    inp: "%rsi",
    len: "%rdx",
    padbit: "%rcx",
    mac: "%rsi",
    nonce: "%rdx",
    d1: "%r8",
    d2: "%r9",
    d3: "%rdi",
    r0: "%r11",
    r1: "%r12",
    s1: "%r13",
    h0: "%r14",
    h1: "%rbx",
    h2: "%r10",
    suffix: "",
    Tx: "",
    Hx: "",
  }
  var code = perlasm.interpolate(blocks[0], scalars, arrays)?
  code += perlasm.interpolate(blocks[1], scalars, arrays)?
  code += perlasm.interpolate(blocks[2], scalars, arrays)?
  code += perlasm.interpolate(blocks[5], scalars, arrays)?
  code += "SYM_FUNC_START(poly1305_init_x86_64)\n.Lpoly1305_init_x86_64:\n"
  code += perlasm.interpolate(blocks[7], scalars, arrays)?
  code += perlasm.interpolate(blocks[12], scalars, arrays)?
  code += perlasm.interpolate(blocks[15], scalars, arrays)?
  code += "SYM_FUNC_END(poly1305_init_x86_64)\n"
  code += "SYM_FUNC_START(poly1305_blocks_x86_64)\n.Lpoly1305_blocks_x86_64:\n"
  code += perlasm.interpolate(blocks[16], scalars, arrays)?
  code += perlasm.interpolate(blocks[4], scalars, arrays)?
  code += perlasm.interpolate(blocks[17], scalars, arrays)?
  code += "SYM_FUNC_END(poly1305_blocks_x86_64)\n"
  code += "SYM_FUNC_START(poly1305_emit_x86_64)\n.Lpoly1305_emit_x86_64:\n"
  code += perlasm.interpolate(blocks[18], scalars, arrays)?
  code += "SYM_FUNC_END(poly1305_emit_x86_64)\n"

  scalars["H0"] = "%xmm0"
  scalars["H1"] = "%xmm1"
  scalars["H2"] = "%xmm2"
  scalars["H3"] = "%xmm3"
  scalars["H4"] = "%xmm4"
  scalars["T0"] = "%xmm5"
  scalars["T1"] = "%xmm6"
  scalars["T2"] = "%xmm7"
  scalars["T3"] = "%xmm8"
  scalars["T4"] = "%xmm9"
  scalars["D0"] = "%xmm10"
  scalars["D1"] = "%xmm11"
  scalars["D2"] = "%xmm12"
  scalars["D3"] = "%xmm13"
  scalars["D4"] = "%xmm14"
  scalars["MASK"] = "%xmm15"
  code += perlasm.interpolate(blocks[19], scalars, arrays)?
  code += perlasm.interpolate(blocks[4], scalars, arrays)?
  code += perlasm.interpolate(blocks[20], scalars, arrays)?
  code += "SYM_FUNC_START(poly1305_blocks_avx)\n.Lpoly1305_blocks_avx:\n"
  code += perlasm.interpolate(blocks[21], scalars, arrays)?
  code += perlasm.interpolate(blocks[22], scalars, arrays)?
  code += perlasm.interpolate(blocks[24], scalars, arrays)?
  code += perlasm.interpolate(blocks[26], scalars, arrays)?
  code += perlasm.interpolate(blocks[27], scalars, arrays)?
  code += "SYM_FUNC_END(poly1305_blocks_avx)\n"
  code += "SYM_FUNC_START(poly1305_emit_avx)\n.Lpoly1305_emit_avx:\n"
  code += perlasm.interpolate(blocks[28], scalars, arrays)?
  code += "SYM_FUNC_END(poly1305_emit_avx)\n"

  scalars["H0"] = "%ymm0"
  scalars["H1"] = "%ymm1"
  scalars["H2"] = "%ymm2"
  scalars["H3"] = "%ymm3"
  scalars["H4"] = "%ymm4"
  scalars["MASK"] = "%ymm5"
  scalars["T4"] = "%ymm6"
  scalars["T0"] = "%ymm7"
  scalars["T1"] = "%ymm8"
  scalars["T2"] = "%ymm9"
  scalars["T3"] = "%ymm10"
  scalars["D0"] = "%ymm11"
  scalars["D1"] = "%ymm12"
  scalars["D2"] = "%ymm13"
  scalars["D3"] = "%ymm14"
  scalars["D4"] = "%ymm15"
  scalars["S4"] = "%ymm5"

  var flag = 0
  while flag <= 1 {
    scalars["suffix"] = if flag == 1 { "_avx512" } else { "" }
    let name = if flag == 1 { "poly1305_blocks_avx512" } else { "poly1305_blocks_avx2" }
    code += f"SYM_FUNC_START({name})\n.L{name}:\n"
    code += perlasm.interpolate(blocks[29], scalars, arrays)?
    code += perlasm.interpolate(blocks[31], scalars, arrays)?
    code += perlasm.interpolate(blocks[33], scalars, arrays)?
    if flag == 1 {
      code += perlasm.interpolate(blocks[35], scalars, arrays)?
    }
    code += perlasm.interpolate(blocks[36], scalars, arrays)?
    code += perlasm.interpolate(blocks[38], scalars, arrays)?
    code += perlasm.interpolate(blocks[40], scalars, arrays)?
    code += perlasm.interpolate(blocks[41], scalars, arrays)?
    if flag == 1 {
      for index in range(5) {
        scalars[f"R{index}"] = f"%zmm{16 + index}"
        scalars[f"S{index + 1}"] = f"%zmm{21 + index}"
        scalars[f"M{index}"] = f"%zmm{25 + index}"
      }
      scalars["PADBIT"] = "%zmm30"
      for name in ["T4", "T0", "T1", "T2", "T3", "D0", "D1", "D2", "D3", "D4", "H0", "H1", "H2", "H3", "H4", "MASK"] {
        scalars[name] = rx"%y".replace(scalars[name], with: "%z")
      }
      code += perlasm.interpolate(blocks[42], scalars, arrays)?
      code += perlasm.interpolate(blocks[43], scalars, arrays)?
      code += perlasm.interpolate(blocks[45], scalars, arrays)?
      for name in ["T0", "T1", "T2", "T3", "T4", "PADBIT", "H0", "H1", "H2", "H3", "H4", "D0", "D1", "D2", "D3", "D4", "MASK"] {
        scalars[name] = rx"%z".replace(scalars[name], with: "%y")
      }
      code += perlasm.interpolate(blocks[46], scalars, arrays)?
      code += perlasm.interpolate(blocks[48], scalars, arrays)?
      code += perlasm.interpolate(blocks[49], scalars, arrays)?
    }
    code += f"SYM_FUNC_END({name})\n"
    flag += 1
  }

  let reg_letter = rx"%r([a-z]+)#d"
  let reg_number = rx"%r([0-9]+)#d"
  let x_any = rx"%x#%[yz]"
  let y_z = rx"%y#%z"
  let z_any = rx"%z#%[yz]"
  let type_number = rx"""(^\.type.*),[0-9]+$"""
  let type_abi = rx"""(^\.type.*),@abi-omnipotent+$"""
  let cfi = rx"""^\.cfi.*"""
  var lines: List[Str] = []
  for line in perlasm.split_perl_lines(code) {
    var current = perlasm.eval_backticks(line, scalars, arrays)?
    current = reg_letter.replace(current, with: r"""%e${1}""")
    current = reg_number.replace(current, with: r"""%r${1}d""")
    if x_any.matches(current) {
      current = x_any.replace(current, with: "%x")
    } else if y_z.matches(current) {
      current = y_z.replace(current, with: "%y")
    } else if z_any.matches(current) {
      current = z_any.replace(current, with: "%z")
    }
    current = perlasm.replace_first(current, type_number, r"""${1}""").text
    current = perlasm.replace_first(current, type_abi, r"""${1},@function""").text
    if cfi.matches(current) {
      continue
    }
    lines += [current]
  }
  out.write_atomic(perlasm.comment_header(text) + lines.join("\n") + "\n")
}

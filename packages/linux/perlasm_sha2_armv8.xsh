##! XSH port of Linux lib/crypto/arm64/sha2-armv8.pl (void flavour).
use perlasm

type NeonState = {
  code: Str,
  a: Str,
  b: Str,
  c: Str,
  d: Str,
  e: Str,
  f: Str,
  g: Str,
  h: Str,
  t0: Str,
  t1: Str,
  t2: Str,
  t3: Str,
  t4: Str,
  v: List[Str],
  x: List[Str],
  j: Int,
  q4: Str,
  q5: Str,
  q6: Str,
  q7: Str,
  q16: Str,
  q17: Str,
  q18: Str,
  q19: Str,
  ktbl: Str,
  xfer: Str,
  actions: List[Int],
  cursor: Int,
  sigma0: List[Int],
  sigma1: List[Int],
  Sigma0: List[Int],
  Sigma1: List[Int],
}

pure emit_op(opcode: Str, args: List[Str]) -> Str {
  let dotted = opcode.replace("_", with: ".")
  let last = args[args.len() - 1]
  var rendered: List[Str] = []
  var index = 0
  while index < args.len() {
    let value = if index == args.len() - 1 and rx"^-?[0-9]+$".matches(last) {
      f"#{last}"
    } else {
      args[index]
    }
    rendered += [value]
    index += 1
  }
  let joined = rendered.join(",")
  f"\t{dotted}\t{joined}\n"
}

pure reg_number(text: Str) -> Str {
  let caps = rx"""[qv]([0-9]+)""".captures(text)
  if caps.len() > 1 { caps[1] } else { "" }
}

pure dscalar(text: Str) -> Str {
  let number = reg_number(text)
  if number == "" { "" } else { f"d{number}" }
}

pure dlo(text: Str) -> Str {
  let number = reg_number(text)
  if number == "" { "" } else { f"v{number}.d[0]" }
}

pure dhi(text: Str) -> Str {
  let number = reg_number(text)
  if number == "" { "" } else { f"v{number}.d[1]" }
}

pure hex8(value: Int) -> Str {
  let digits = "0123456789abcdef"
  var current = value
  var out = ""
  var index = 0
  while index < 8 {
    let digit = current % 16
    out = digits.byte_slice(digit, 1) + out
    current = current / 16
    index += 1
  }
  out
}

pure unsha256(mnemonic: Str, arg: Str) -> Result[Str, Error] {
  let base = if mnemonic == "sha256h" {
    1577074688
  } else if mnemonic == "sha256h2" {
    1577078784
  } else if mnemonic == "sha256su0" {
    1579689984
  } else if mnemonic == "sha256su1" {
    1577082880
  } else {
    return Err(perlasm.PerlasmError.Failed(kind: "perlasm-sha2", message: f"unknown sha256 opcode {mnemonic}"))
  }
  let caps = rx"""[qv]([0-9]+)[^,]*,\s*[qv]([0-9]+)[^,]*(?:,\s*[qv]([0-9]+))?""".captures(arg)
  guard caps.len() > 2 else {
    return Err(perlasm.PerlasmError.Failed(kind: "perlasm-sha2", message: f"cannot parse operands '{arg}' for {mnemonic}"))
  }
  let r1 = caps[1] as Int
  let r2 = caps[2] as Int
  let r3 = if caps.len() > 3 and caps[3] != "" { caps[3] as Int } else { 0 }
  let opcode = base.word_or(r1).word_or(r2.word_shl(5)).word_or(r3.word_shl(16))
  Ok(f".inst\t0x{hex8(opcode)}\t//{mnemonic} {arg}")
}

pure run_action(state: NeonState, id: Int) -> NeonState {
  if id == 0 {
    let nh = state.v[7]
    return {
      ...state,
      a: state.v[0],
      b: state.v[1],
      c: state.v[2],
      d: state.v[3],
      e: state.v[4],
      f: state.v[5],
      g: state.v[6],
      h: nh,
      code: state.code + emit_op("add", [nh, nh, state.t1]),
    }
  }
  if id == 1 {
    return {
      ...state,
      code: state.code
        + emit_op("add", [state.a, state.a, state.t4])
        + emit_op("and", [state.t1, state.f, state.e]),
    }
  }
  if id == 2 {
    return {...state, code: state.code + emit_op("bic", [state.t4, state.g, state.e])}
  }
  if id == 3 {
    let rotation = f"ror#{state.Sigma1[1] - state.Sigma1[0]}"
    return {...state, code: state.code + emit_op("eor", [state.t0, state.e, state.e, rotation])}
  }
  if id == 4 {
    return {...state, code: state.code + emit_op("add", [state.a, state.a, state.t2])}
  }
  if id == 5 {
    return {...state, code: state.code + emit_op("orr", [state.t1, state.t1, state.t4])}
  }
  if id == 6 {
    let rotation = f"ror#{state.Sigma1[2] - state.Sigma1[0]}"
    return {...state, code: state.code + emit_op("eor", [state.t0, state.t0, state.e, rotation])}
  }
  if id == 7 {
    let rotation = f"ror#{state.Sigma0[1] - state.Sigma0[0]}"
    return {...state, code: state.code + emit_op("eor", [state.t4, state.a, state.a, rotation])}
  }
  if id == 8 {
    return {...state, code: state.code + emit_op("add", [state.h, state.h, state.t1])}
  }
  if id == 9 {
    return {...state, code: state.code + emit_op("ror", [state.t0, state.t0, f"#{state.Sigma1[0]}"])}
  }
  if id == 10 {
    return {...state, code: state.code + emit_op("eor", [state.t2, state.a, state.b])}
  }
  if id == 11 {
    let rotation = f"ror#{state.Sigma0[2] - state.Sigma0[0]}"
    return {...state, code: state.code + emit_op("eor", [state.t4, state.t4, state.a, rotation])}
  }
  if id == 12 {
    return {...state, code: state.code + emit_op("add", [state.h, state.h, state.t0])}
  }
  if id == 13 {
    var text = ""
    if state.j.word_and(15) != 15 {
      text += emit_op("ldr", [state.t1, f"[sp,#{4 * ((state.j + 1).word_and(15))}]"])
    }
    if state.j == 15 {
      text += emit_op("ldr", [state.t1, f"[{state.ktbl}]"])
    }
    text += emit_op("and", [state.t3, state.t3, state.t2])
    return {...state, code: state.code + text}
  }
  if id == 14 {
    return {...state, code: state.code + emit_op("ror", [state.t4, state.t4, f"#{state.Sigma0[0]}"])}
  }
  if id == 15 {
    return {...state, code: state.code + emit_op("add", [state.d, state.d, state.h])}
  }
  if id == 16 {
    return {...state, code: state.code + emit_op("eor", [state.t3, state.t3, state.b])}
  }
  if id == 17 {
    let v = state.v
    let rotated = [v[7], v[0], v[1], v[2], v[3], v[4], v[5], v[6]]
    return {...state, j: state.j + 1, v: rotated, t2: state.t3, t3: state.t2}
  }
  state
}

pure own(state: NeonState, opcode: Str, args: List[Str]) -> NeonState {
  {...state, code: state.code + emit_op(opcode, args)}
}

pure step_state(state: NeonState) -> NeonState {
  let id = state.actions[state.cursor]
  let next = run_action(state, id)
  {...next, cursor: state.cursor + 1}
}

pure eval_many(state: NeonState, count: Int) -> NeonState {
  var current = state
  var index = 0
  while index < count {
    current = step_state(current)
    index += 1
  }
  current
}

pure rotate_x(state: NeonState) -> NeonState {
  let x = state.x
  {...state, x: [x[1], x[2], x[3], x[0]]}
}

pure xupdate(state: NeonState) -> NeonState {
  let s0 = state.sigma0
  let s1 = state.sigma1
  var current = own(state, "ext_8", [state.q4, state.x[0], state.x[1], "4"])
  current = eval_many(current, 3)
  current = own(current, "ext_8", [current.q7, current.x[2], current.x[3], "4"])
  current = eval_many(current, 2)
  current = own(current, "mov", [dscalar(current.q19), dhi(current.x[3])])
  current = eval_many(current, 2)
  current = own(current, "ushr_32", [current.q6, current.q4, f"{s0[0]}"])
  current = eval_many(current, 1)
  current = own(current, "ushr_32", [current.q5, current.q4, f"{s0[2]}"])
  current = eval_many(current, 1)
  current = own(current, "add_32", [current.x[0], current.x[0], current.q7])
  current = eval_many(current, 1)
  current = own(current, "sli_32", [current.q6, current.q4, f"{32 - s0[0]}"])
  current = eval_many(current, 2)
  current = own(current, "ushr_32", [current.q7, current.q4, f"{s0[1]}"])
  current = eval_many(current, 2)
  current = own(current, "eor_8", [current.q5, current.q5, current.q6])
  current = eval_many(current, 2)
  current = own(current, "sli_32", [current.q7, current.q4, f"{32 - s0[1]}"])
  current = eval_many(current, 2)
  current = own(current, "ushr_32", [current.q16, current.q19, f"{s1[0]}"])
  current = eval_many(current, 2)
  current = own(current, "eor_8", [current.q5, current.q5, current.q7])
  current = eval_many(current, 2)
  current = own(current, "sli_32", [current.q16, current.q19, f"{32 - s1[0]}"])
  current = eval_many(current, 2)
  current = own(current, "ushr_32", [current.q17, current.q19, f"{s1[2]}"])
  current = eval_many(current, 2)
  current = own(current, "ushr_32", [current.q7, current.q19, f"{s1[1]}"])
  current = eval_many(current, 2)
  current = own(current, "add_32", [current.x[0], current.x[0], current.q5])
  current = eval_many(current, 2)
  current = own(current, "sli_u32", [current.q7, current.q19, f"{32 - s1[1]}"])
  current = eval_many(current, 2)
  current = own(current, "eor_8", [current.q17, current.q17, current.q16])
  current = eval_many(current, 3)
  current = own(current, "eor_8", [current.q17, current.q17, current.q7])
  current = eval_many(current, 3)
  current = own(current, "add_32", [current.x[0], current.x[0], current.q17])
  current = eval_many(current, 3)
  current = own(current, "ushr_32", [current.q18, current.x[0], f"{s1[0]}"])
  current = eval_many(current, 1)
  current = own(current, "ushr_32", [current.q19, current.x[0], f"{s1[2]}"])
  current = eval_many(current, 2)
  current = own(current, "sli_32", [current.q18, current.x[0], f"{32 - s1[0]}"])
  current = eval_many(current, 1)
  current = own(current, "ushr_32", [current.q17, current.x[0], f"{s1[1]}"])
  current = eval_many(current, 2)
  current = own(current, "eor_8", [current.q19, current.q19, current.q18])
  current = eval_many(current, 2)
  current = own(current, "sli_32", [current.q17, current.x[0], f"{32 - s1[1]}"])
  current = eval_many(current, 2)
  current = own(current, "ld1_32", [f"{{{current.q4}}}", f"[{current.ktbl}], #16"])
  current = eval_many(current, 1)
  current = own(current, "eor_8", [current.q19, current.q19, current.q17])
  current = eval_many(current, 2)
  current = own(current, "eor_8", [current.q17, current.q17, current.q17])
  current = eval_many(current, 2)
  current = own(current, "mov", [dhi(current.q17), dlo(current.q19)])
  current = eval_many(current, 3)
  current = own(current, "add_32", [current.x[0], current.x[0], current.q17])
  current = eval_many(current, 3)
  current = own(current, "add_32", [current.q4, current.q4, current.x[0]])
  while current.cursor < current.actions.len() - 1 {
    current = step_state(current)
  }
  current = own(current, "st1_32", [f"{{{current.q4}}}", f"[{current.xfer}], #16"])
  current = step_state(current)
  rotate_x(current)
}

pure xpreload(state: NeonState) -> NeonState {
  var current = eval_many(state, 2)
  current = own(current, "ld1_8", [f"{{{current.x[0]}}}", "[x1],#16"])
  current = eval_many(current, 2)
  current = own(current, "ld1_32", [f"{{{current.q4}}}", f"[{current.ktbl}],#16"])
  current = eval_many(current, 4)
  current = own(current, "rev32", [current.x[0], current.x[0]])
  current = eval_many(current, 4)
  current = own(current, "add_32", [current.q4, current.q4, current.x[0]])
  while current.cursor < current.actions.len() {
    current = step_state(current)
  }
  current = own(current, "st1_32", [f"{{{current.q4}}}", f"[{current.xfer}], #16"])
  rotate_x(current)
}

## Generates sha256-core.S or sha512-core.S from the pinned sha2-armv8.pl source.
export proc generate(source_root: Path, bits: Int, out: Path) [fs, error] {
  guard bits == 256 or bits == 512 else {
    return Err(perlasm.PerlasmError.Failed(kind: "perlasm-sha2", message: f"unsupported SHA width {bits}"))
  }
  let script = fp"{source_root}/lib/crypto/arm64/sha2-armv8.pl"
  let text = script.read_text()?
  let blocks = perlasm.extract_heredocs(text)?
  guard blocks.len() == 22 else {
    return Err(perlasm.PerlasmError.Failed(kind: "perlasm-sha2", message: f"expected 22 heredocs, found {blocks.len()}"))
  }
  let size = if bits == 512 { 8 } else { 4 }
  let rounds = if bits == 512 { 80 } else { 64 }
  let reg = if bits == 512 { "x" } else { "w" }
  let sigma0 = if bits == 512 { [28, 34, 39] } else { [2, 13, 22] }
  let sigma1 = if bits == 512 { [14, 18, 41] } else { [6, 11, 25] }
  let sm0 = if bits == 512 { [1, 8, 7] } else { [7, 18, 3] }
  let sm1 = if bits == 512 { [19, 61, 6] } else { [17, 19, 10] }
  let function = f"sha{bits}_block_data_order"
  var scalars: Map[Str] = {
    BITS: f"{bits}",
    SZ: f"{size}",
    rounds: f"{rounds}",
    reg_t: reg,
    func: function,
    ctx: "x0",
    inp: "x1",
    num: "x2",
    Ktbl: "x30",
    A: f"{reg}20",
    B: f"{reg}21",
    C: f"{reg}22",
    D: f"{reg}23",
    E: f"{reg}24",
    F: f"{reg}25",
    G: f"{reg}26",
    H: f"{reg}27",
    t0: f"{reg}16",
    t1: f"{reg}17",
    t2: f"{reg}19",
    t3: f"{reg}28",
  }
  var word_x: List[Str] = []
  for index in [3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 0, 1, 2] {
    word_x += [f"{reg}{index}"]
  }
  var arrays: Map[List[Str]] = {
    Sigma0: [f"{sigma0[0]}", f"{sigma0[1]}", f"{sigma0[2]}"],
    Sigma1: [f"{sigma1[0]}", f"{sigma1[1]}", f"{sigma1[2]}"],
    sigma0: [f"{sm0[0]}", f"{sm0[1]}", f"{sm0[2]}"],
    sigma1: [f"{sm1[0]}", f"{sm1[1]}", f"{sm1[2]}"],
    X: word_x,
  }
  var code = ""
  var v: List[Str] = []
  for index in range(20, 28) {
    v += [f"{reg}{index}"]
  }
  code += perlasm.interpolate(blocks[8], scalars, arrays)?
  if size == 4 {
    code += perlasm.interpolate(blocks[9], scalars, arrays)?
  }
  code += perlasm.interpolate(blocks[10], scalars, arrays)?
  var i = 0
  while i < 32 {
    if i == 16 {
      code += ".Loop_16_xx:\n"
    }
    let j = (i + 1).word_and(15)
    let t0_value = word_x[(i - 8).word_and(15)]
    let t1_value = word_x[(i - 9).word_and(15)]
    let t2_value = word_x[(i - 10).word_and(15)]
    let top = if i < 11 { word_x[i + 3] } else { t0_value }
    scalars["i"] = f"{i}"
    scalars["j"] = f"{j}"
    scalars["a"] = v[0]
    scalars["b"] = v[1]
    scalars["c"] = v[2]
    scalars["d"] = v[3]
    scalars["e"] = v[4]
    scalars["f"] = v[5]
    scalars["g"] = v[6]
    scalars["h"] = v[7]
    scalars["T0"] = top
    scalars["T1"] = t1_value
    scalars["T2"] = t2_value
    if i < 16 {
      code += perlasm.interpolate(blocks[0], scalars, arrays)?
    }
    if i < 13 and i.word_and(1) != 0 {
      code += perlasm.interpolate(blocks[1], scalars, arrays)?
    }
    if i == 13 {
      code += perlasm.interpolate(blocks[2], scalars, arrays)?
    }
    if i >= 14 {
      code += perlasm.interpolate(blocks[3], scalars, arrays)?
    }
    if i > 0 and i < 16 {
      code += perlasm.interpolate(blocks[4], scalars, arrays)?
    }
    if i >= 11 {
      code += perlasm.interpolate(blocks[5], scalars, arrays)?
    }
    if i < 15 {
      code += perlasm.interpolate(blocks[6], scalars, arrays)?
    }
    if i >= 15 {
      code += perlasm.interpolate(blocks[7], scalars, arrays)?
    }
    let swap = scalars["t2"]
    scalars["t2"] = scalars["t3"]
    scalars["t3"] = swap
    v = [v[7], v[0], v[1], v[2], v[3], v[4], v[5], v[6]]
    i += 1
  }
  code += perlasm.interpolate(blocks[11], scalars, arrays)?
  if size == 8 {
    code += perlasm.interpolate(blocks[12], scalars, arrays)?
  }
  if size == 4 {
    code += perlasm.interpolate(blocks[13], scalars, arrays)?
  }
  code += perlasm.interpolate(blocks[14], scalars, arrays)?

  if size == 4 {
    scalars["Ktbl"] = "x3"
    scalars["ABCD"] = "v0.16b"
    scalars["EFGH"] = "v1.16b"
    scalars["abcd"] = "v2.16b"
    scalars["W0"] = "v16.4s"
    scalars["W1"] = "v17.4s"
    scalars["ABCD_SAVE"] = "v18.16b"
    scalars["EFGH_SAVE"] = "v19.16b"
    arrays["MSG"] = ["v4.16b", "v5.16b", "v6.16b", "v7.16b"]
    code += perlasm.interpolate(blocks[15], scalars, arrays)?
    var round = 0
    while round < 12 {
      code += perlasm.interpolate(blocks[16], scalars, arrays)?
      let swap = scalars["W0"]
      scalars["W0"] = scalars["W1"]
      scalars["W1"] = swap
      let msg = arrays.get("MSG") ?? []
      arrays["MSG"] = [msg[1], msg[2], msg[3], msg[0]]
      round += 1
    }
    code += perlasm.interpolate(blocks[17], scalars, arrays)?

    scalars["A"] = "w3"
    scalars["B"] = "w4"
    scalars["C"] = "w5"
    scalars["D"] = "w6"
    scalars["E"] = "w7"
    scalars["F"] = "w8"
    scalars["G"] = "w9"
    scalars["H"] = "w10"
    scalars["t0"] = "w11"
    scalars["t1"] = "w12"
    scalars["t2"] = "w13"
    scalars["t3"] = "w14"
    scalars["t4"] = "w15"
    scalars["Ktbl"] = "x16"
    scalars["Xfer"] = "x17"
    scalars["T0"] = "q4"
    scalars["T1"] = "q5"
    scalars["T2"] = "q6"
    scalars["T3"] = "q7"
    scalars["T4"] = "q16"
    scalars["T5"] = "q17"
    scalars["T6"] = "q18"
    scalars["T7"] = "q19"
    arrays["X"] = ["q0", "q1", "q2", "q3"]

    code += perlasm.interpolate(blocks[18], scalars, arrays)?
    var actions: List[Int] = []
    var copy = 0
    while copy < 4 {
      var id = 0
      while id < 18 {
        actions += [id]
        id += 1
      }
      copy += 1
    }
    var state = NeonState(
      code: code,
      a: "",
      b: "",
      c: "",
      d: "",
      e: "",
      f: "",
      g: "",
      h: "",
      t0: "w11",
      t1: "w12",
      t2: "w13",
      t3: "w14",
      t4: "w15",
      v: ["w3", "w4", "w5", "w6", "w7", "w8", "w9", "w10"],
      x: ["q0", "q1", "q2", "q3"],
      j: 0,
      q4: "q4",
      q5: "q5",
      q6: "q6",
      q7: "q7",
      q16: "q16",
      q17: "q17",
      q18: "q18",
      q19: "q19",
      ktbl: "x16",
      xfer: "x17",
      actions: actions,
      cursor: 0,
      sigma0: sm0,
      sigma1: sm1,
      Sigma0: sigma0,
      Sigma1: sigma1,
    )
    var update = 0
    while update < 4 {
      state = xupdate({...state, actions: actions, cursor: 0})
      update += 1
    }
    scalars["t2"] = state.t2
    scalars["t3"] = state.t3
    code = state.code + perlasm.interpolate(blocks[19], scalars, arrays)?
    var preload_state = {...state, code: code, cursor: 0}
    var preload = 0
    while preload < 4 {
      preload_state = xpreload(preload_state)
      preload_state = {...preload_state, cursor: 0}
      preload += 1
    }
    state = preload_state
    scalars["t2"] = state.t2
    scalars["t3"] = state.t3
    code = state.code + perlasm.interpolate(blocks[20], scalars, arrays)?
  }
  code += perlasm.interpolate(blocks[21], scalars, arrays)?

  let sha_instruction = rx"""\b(sha256\w+)\s+([qv].*)"""
  let q_register = rx"""\bq([0-9]+)\b"""
  let byte_suffix = rx"""\.[ui]?8(\s)"""
  let word_suffix = rx"""\.\w?32\b"""
  let b16_suffix = rx"""\.16b"""
  let four_s_suffix = rx"""\.4s"""
  let load_store_zero = rx"""(ld|st)1[^\x5b]+\[0\]"""
  var lines: List[Str] = []
  for line in perlasm.split_perl_lines(code) {
    var current = perlasm.eval_backticks(line, scalars, arrays)?
    let found = sha_instruction.find(current)
    if !found.is_empty() {
      let item = found[0]
      let matched = current.byte_slice(item.start, item.end - item.start)
      let caps = sha_instruction.captures(matched)
      guard caps.len() >= 3 else {
        return Err(perlasm.PerlasmError.Failed(kind: "perlasm-sha2", message: f"bad sha256 line '{current}'"))
      }
      let replacement = unsha256(caps[1], caps[2])?
      current = f"{current.byte_slice(0, item.start)}{replacement}{current.byte_slice(item.end)}"
    }
    current = q_register.replace(current, with: r"""v${1}.16b""")
    current = perlasm.replace_first(current, byte_suffix, r"""${1}""").text
    if word_suffix.matches(current) {
      current = perlasm.replace_first(current, word_suffix, "").text
      current = b16_suffix.replace(current, with: ".4s")
    }
    if load_store_zero.matches(current) {
      current = four_s_suffix.replace(current, with: ".s")
    }
    lines += [current]
  }
  out.write_atomic(perlasm.comment_header(text) + lines.join("\n") + "\n")
}

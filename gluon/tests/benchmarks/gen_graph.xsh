##! Write a Ninja manifest of independent no-op edges and create their outputs.

proc main(...argv: List[Str]) {
  guard argv.len() == 2 else {
    eprint "usage: gen_graph.xsh <dir> <edges>"
    exit 2
  }
  let directory = fp"{argv[0]}"
  let edges = argv[1] as Int
  directory.mkdir()
  var outputs = []
  var statements = ["rule noop", "  command = true"]
  for index in range(1, edges + 1) {
    let output = f"o{index}.o"
    outputs += [output]
    statements += [f"build {output}: noop"]
    fp"{directory}/{output}".touch()
  }

  statements += ["default " + outputs.join(" ")]
  fp"{directory}/build.ninja".write_lines(statements)
}

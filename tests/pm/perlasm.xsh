use packages.linux.perlasm as perlasm

# Expected output literals below were captured from Perl 5 running the same
# interpolation and arithmetic, or copied from the checked-in output file.
test test_perlasm_extract_heredocs_reads_each_block {
  let script = "$code = <<___;\n\tmov\t$x, {$x}\n___\n$code = <<___;\n\teor\t$z\n___\n"
  let blocks = perlasm.extract_heredocs(script)?
  assert blocks == ["\tmov\t$x, {$x}\n", "\teor\t$z\n"]
}

test test_perlasm_interpolate_matches_perl_output {
  let scalars: Map[Str] = {ctx: "x0", T0: "v0.4s"}
  let arrays: Map[List[Str]] = {X: ["q0", "q1", "q2"], Sigma1: ["6", "11", "25"]}
  assert perlasm.interpolate(r"""\tmov\t$ctx,{$T0}""", scalars, arrays)? == "\tmov\tx0,{v0.4s}"
  assert perlasm.interpolate(r"""\t@X[0],$X[1],@Sigma1[2]""", scalars, arrays)? == "\tq0,q1,25"
  assert perlasm.interpolate(r"""a\_b\@c\$d\qe""", scalars, arrays)? == "a_b@c$dqe"
}

test test_perlasm_eval_expr_matches_perl_output {
  assert perlasm.eval_expr("log(256)/log(2)", {}, {})? == 8
  assert perlasm.eval_expr("4*($i+1)+2", {i: "3"}, {})? == 18
  assert perlasm.eval_expr("4*(($i+1)&15)", {i: "15"}, {})? == 0
  let rendered = perlasm.interpolate(r"""\t# `4*($i+1)+2` and `log(256)/log(2)`""", {i: "3"}, {})?
  assert perlasm.eval_backticks(rendered, {}, {})? == "\t# 18 and 8"
}

test test_perlasm_replace_first_changes_only_the_first_match {
  let replaced = perlasm.replace_first("mov x0, x0", rx"x([0-9])", "w$1")
  assert replaced.matched
  assert replaced.text == "mov w0, x0"
  let missed = perlasm.replace_first("mov x0", rx"v[0-9]", "q0")
  assert !missed.matched
  assert missed.text == "mov x0"
}

test test_perlasm_comment_header_matches_checked_in_output {
  let input = "#! /usr/bin/env perl\n# SPDX-License-Identifier: GPL-2.0\n\n# This code is taken from the OpenSSL project but the author (Andy Polyakov)\nprint \"x\";\n"
  let checked = p"packages/linux/files/generated/sha256-core.S".read_text()?
  let checked_prefix = checked.split("\n")[..3].join("\n") + "\n"
  assert perlasm.comment_header(input) == checked_prefix
  assert perlasm.split_perl_lines("a\nb\n\n") == ["a", "b"]
}

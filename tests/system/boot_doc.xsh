##! docs/BOOT.md quotes the files it describes and links to files that exist.

type Excerpt = {source: Str, text: Str}

const source_mark = "<!-- source: "

pure excerpts(lines: List[Str]) -> List[Excerpt] {
  var out: List[Excerpt] = []
  var source = ""
  var body: List[Str] = []
  var inside = false
  for line in lines {
    if line.starts_with(source_mark) {
      source = line.replace(source_mark, with: "").replace(" -->", with: "")
    } else if inside and line == "```" {
      out += [{source, text: body.join("\n")}]
      source = ""
      body = []
      inside = false
    } else if inside {
      body += [line]
    } else if source != "" and line.starts_with("```") {
      inside = true
    }
  }
  out
}

test test_boot_doc_excerpts_match_their_sources [fs, error] {
  let doc = p"docs/BOOT.md".read_text()?
  let found = excerpts(doc.split("\n"))
  assert found.len() == doc.split(source_mark).len() - 1
  assert found.len() > 0
  for excerpt in found {
    assert excerpt.text in fp"{excerpt.source}".read_text()?, f"{excerpt.source} no longer contains: {excerpt.text}"
  }
}

test test_boot_doc_links_resolve [fs, error] {
  let doc = p"docs/BOOT.md".read_text()?
  for part in doc.split("](") |> drop(1) {
    let target = part.split(")")[0].split("#")[0]
    continue when target == ""
    assert fp"docs/{target}".exists()?, f"docs/BOOT.md links to {target}, which does not exist"
  }
}

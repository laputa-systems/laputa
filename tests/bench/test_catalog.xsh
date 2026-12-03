test test_catalog_inventory_rejects_changes [fs, process, env, error] { |ctx|
  let checkout = path.absolute(p".")?
  let root = test.temp_dir(ctx, name: "catalog-inventory")?
  fp"{root}/packages".symlink(to: fp"{checkout}/packages")?
  fp"{root}/bench".mkdir()?
  let inventory = fp"{root}/bench/catalog-x86_64-musl.txt"
  let names = p"bench/catalog-x86_64-musl.txt".read_lines()?
  let xsh = process.which("xsh")?
  let output = fp"{root}/output"
  let errors = fp"{root}/errors"
  let command = process.command_argv(xsh, [xsh, f"{checkout}/bench/catalog.xsh"], cwd: root, stdout: output, stderr: errors)

  inventory.write(names.join("\n") + "\n")?
  assert process.run(command)?.ok
  assert f"validated {names.len()} packages including baselayout" in output.read_text()?

  inventory.write([name for name in names if name != "baselayout"].join("\n") + "\n")?
  assert !process.run(command)?.ok
  assert "extra=baselayout" in errors.read_text()?

  inventory.write(names.join("\n") + "\nzz-not-a-package\n")?
  assert !process.run(command)?.ok
  assert "missing=zz-not-a-package" in errors.read_text()?

  inventory.write([name for name in names if name != "baselayout"].join("\n") + "\nzz-not-a-package\n")?
  assert !process.run(command)?.ok
  assert "missing=zz-not-a-package extra=baselayout" in errors.read_text()?
}

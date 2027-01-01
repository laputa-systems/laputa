use packages.linux.timeconst

# The independent reference is Linux 7.2.15's timeconst.bc run with GNU bc.
test test_linux_timeconst_matches_upstream_for_kernel_hz_choices {
  let cases = [
    {hz: 100, digest: "68e56a179e83c5655e7c42654fd58721847de4a3ff71ac4883face709cd155a9"},
    {hz: 250, digest: "664c2e5a8ed45eb327f0f1b1ee83249a24f98ee67f3bcb313a4d0bf99202ceed"},
    {hz: 300, digest: "f367732dc75565bd493d6afbb64661311c629daa2bf51e964ea09e7bbb6a7018"},
    {hz: 1000, digest: "96bcb0c7b6fe64d9170a13cc5994f89fca34bbb2a8bcc66237bb820948d9d318"},
  ]

  for case in cases {
    let output = timeconst.linux_timeconst(case.hz)?
    assert bytes.from_text(output).sha256().hex() == case.digest
  }

  assert timeconst.linux_timeconst(250)? == p"packages/linux/files/generated/timeconst.h".read_text()?
  assert timeconst.linux_timeconst(99) is Err(_)
  assert timeconst.linux_timeconst(1001) is Err(_)
}

test test_linux_timeconst_rejects_unrecognized_upstream_generator {
  tempdir root {
    let generator = fp"{root}/kernel/time/timeconst.bc"
    generator.parent().mkdir()?
    generator.write("changed generator\n")?
    let config = fp"{root}/config"
    config.write("CONFIG_HZ=250\n")?
    let output = fp"{root}/timeconst.h"
    let runner = process.which("xsh")?
    let result = run.capture --text $runner "packages/linux/timeconst-run.xsh" "--" $root $config $output
    assert !result.status.ok
    assert "upstream timeconst generator changed" in result.stderr
    assert !output.exists()?
  }
}

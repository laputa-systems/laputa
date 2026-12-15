##! Behavior coverage for the libdrm benchmark's anchor, verdict and oracle.

use libdrm

pure sample_anchor() -> libdrm.Anchor {
  var metrics: Map[libdrm.Metric] = {[f"{phase}"]: libdrm.Metric(value: 1.0, tolerance: 0.1) for phase in libdrm.PHASES}
  libdrm.Anchor(commit: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", host: "host", date: "2026-11-20", metrics:)
}

test test_anchor_parsing [fs, error] { |ctx|
  let directory = test.temp_dir(ctx, name: "anchor")?
  directory.mkdir()
  let file = fp"{directory}/anchor.json"
  let data = sample_anchor()
  file.write(json.encode(data)?)
  assert libdrm.load_anchor(file)? == data
  var metrics = data.metrics
  metrics["noop"] = libdrm.Metric(value: -1.0, tolerance: 0.1)
  file.write(json.encode({...data, metrics})?)
  match libdrm.load_anchor(file) {
    Ok(_) => test.fail("a negative anchor value was accepted")
    Err(libdrm.LibdrmError.Invalid {..}) => {}
    Err(error) => return Err(error)
  }
}

test test_verdicts [error] {
  var values: Map[Float] = {[f"{phase}"]: 1.0 for phase in libdrm.PHASES}
  let anchor = sample_anchor()
  assert libdrm.verdict(anchor, values, true, "host").outcome == .WithinBudget
  values["build"] = 1.2
  assert libdrm.verdict(anchor, values, true, "host").outcome == .Regression
  assert libdrm.verdict(anchor, values, false, "host").outcome == .Inconclusive
  assert libdrm.verdict(null, values, true, "host").outcome == .Inconclusive
  assert libdrm.verdict(anchor, values, true, "other").outcome == .Inconclusive
}

test test_oracle_rejects_missing_work_and_mismatches [error] {
  let good = libdrm.State(libdrm.Counts(build: 7, noop: 0, incremental: 2), ["a.o", "libdrm.so.2.134.0"])
  libdrm.check_oracle(good, good)
  let rejected = [
    libdrm.State(libdrm.Counts(build: 7, noop: 1, incremental: 2), good.outputs),
    libdrm.State(good.counts, ["a.o"]),
    libdrm.State(libdrm.Counts(build: 7, noop: 0, incremental: 0), good.outputs),
  ]
  for bad in rejected {
    match libdrm.check_oracle(good, bad) {
      Ok(_) => test.fail("the oracle accepted a mismatched build")
      Err(libdrm.LibdrmError.Invalid {..}) => {}
      Err(error) => return Err(error)
    }
  }
}

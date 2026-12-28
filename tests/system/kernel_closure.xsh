##! Keep the kernel inventory tied to the pinned kernel, Linux builds and observed consumers.
use system.execution_census as census

enum Product: Str {
  Server = "server",
  VirtualDesktop = "virtual-desktop",
  PhysicalDesktop = "physical-desktop",
  Host = "virtualization-host",
}
enum Architecture: Str { X86 = "x86_64", Arm = "aarch64" }
enum Evidence: Str { Paired = "paired", Fixture = "fixture", Missing = "missing" }
enum Cohort: Str {
  Baseline = "baseline",
  Device = "device",
  Clock = "clock",
  Network = "network",
  Storage = "storage",
  Login = "ssh-login",
  Recovery = "recovery",
}

type Requirement = {
  product: Product,
  consumer: Str,
  linux: Str,
  contract: Str,
  status: Evidence,
  cohort: Cohort?,
  fixture: Str?,
  gap: Str?,
}
type Inventory = {asterinas: Str, architectures: List[Architecture], requirement: List[Requirement]}

proc inventory() -> Result[Inventory, Error] {
  toml.decode(p"qualification/kernel-closure.toml".read_text()?)?.require()?
}

test test_kernel_closure_matches_the_pin_and_linux_builds [fs, error] {
  let data = inventory()?
  let pins = p"infra/asterinas/inputs.lock".read_lines()?
  assert f"ASTERINAS_COMMIT={data.asterinas}" in pins
  assert data.architectures == [X86, Arm]
  for arch in data.architectures {
    let config = fp"packages/linux/files/config/{arch}/base-{arch}.fragment".read_lines()?
    for item in data.requirement {
      assert f"{item.linux}=y" in config, f"{arch}: {item.consumer} needs {item.linux}"
    }
  }
}

test test_every_census_package_has_a_kernel_consumer [fs, error] {
  let data = inventory()?
  let consumers = [item.consumer for item in data.requirement]
  let entries = json.read(p"qualification/execution-census/programs.json")?.require(List[census.Known])?
  for entry in entries {
    let owner = entry.package
    assert owner == "" or owner in consumers, f"missing kernel requirements for {owner}"
  }
}

test test_kernel_evidence_keeps_missing_proofs_visible [fs, error] {
  let data = inventory()?
  let products = [Server, VirtualDesktop, PhysicalDesktop, Host]
  let server = [item.cohort for item in data.requirement if item.product == Server and item.consumer == "xinit"]
  assert Recovery in server
  let present = [item.product for item in data.requirement]
  for product in products {
    assert product in present, f"missing {product}"
  }
  var seen = []
  for item in data.requirement {
    let key = f"{item.product}/{item.consumer}/{item.contract}"
    assert item.consumer != "" and item.contract != ""
    assert key not in seen, key
    seen += [key]
    let {fixture, gap, ..} = item
    if fixture != null {
      assert item.status == Fixture and gap == null and item.cohort == null, key
      assert fixture.ends_with(".xsh") and fp"{fixture}".exists()?, key
    } else if gap != null {
      assert item.status == Missing and gap != "" and item.cohort == null, key
    } else {
      assert item.status == Paired and item.cohort != null, key
    }
  }
}

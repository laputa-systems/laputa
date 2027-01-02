##! Build what a Workstation drill boots, then run the drill.
##!   xsh ci/workstation.xsh -- census [--profile qemu-workstation] [--previous REPORT]
##!   xsh ci/workstation.xsh -- wifi|wifi-station
##!   xsh ci/workstation.xsh -- wifi-native --hostapd DIRECTORY
##! It runs from the checkout root with the environment that the Makefile gives an XSH command.
use seed.world

type Drill = {packages: List[Str], profile: Str, command: List[Str]}

# The packages hold kernels and peers for the guest that no profile installs.
pure drill_of(name: Str, profile: Str, previous: Str, hostapd: Str) -> Result[Drill, Error] {
  let wifi = "tests/integration/workstation_wifi.xsh"
  match name {
    "census" => Ok(Drill(
      packages: ["linux-exec-trace"],
      profile:,
      command: ["qualification/execution-census/census.xsh", "--", "--profile-name", profile, "--previous", previous],
    ))
    "wifi" => Ok(Drill(packages: ["linux-hwsim", "wpa_supplicant-ap"], profile:, command: [wifi]))
    "wifi-station" => Ok(Drill(packages: ["linux-hwsim", "wpa_supplicant-ap"], profile:, command: [wifi, "--", "--station"]))
    "wifi-native" => {
      fail "HOSTAPD names the directory with hostapd (docs/TINYLAND.md#experimental-native-wi-fi-station)" when hostapd == ""
      Ok(Drill(packages: ["linux-hwsim"], profile: "qemu-workstation-station", command: [wifi, "--", "--hostapd", hostapd]))
    }
    else => fail f"no drill is named {name}: use census, wifi, wifi-station or wifi-native"
  }
}

cli main(name: Str, arch = "x86_64", jobs = 4, profile = "qemu-workstation", previous = "", hostapd = "") [fs, net, process, env, time, error] {
  let drill = drill_of(name, profile, previous, hostapd)?
  let host = e"XSH_HOST"?
  world.world_command(fs.cwd()?, world.WorldArgs(command: "build", arch:, packages: drill.packages, stop: "", jobs:, repo: ""))
  run $host laputa.xsh -- build $drill.profile
  let command = drill.command
  run $host @command
}

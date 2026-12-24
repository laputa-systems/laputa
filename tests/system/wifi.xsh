##! Names of Wi-Fi networks and the configuration that holds the saved ones.
use profiles.qemu-workstation.usr.lib.laputa.wifi as wifi

const KEY = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"
const EMPTY = wifi.Config(head: ["ctrl_interface=/run/wpa_supplicant"], networks: [])

pure in_range(name: Str, protection: wifi.Protection) -> Result[wifi.Network, Error] {
  wifi.Network(ssid: bytes.from_text(name).hex(), signal: -50, protection:)
}

test test_a_name_is_shown_only_when_a_person_can_type_it [error] {
  for name in ["home", "Café 日本", "x\" $(id); y", "-x", "a".repeat(32)?] {
    assert wifi.name_of(wifi.hex_of(name)?) == name
  }
  for name in ["", " home", "home ", "a\nb", "a\u{1b}[2J", "a\u{0}", "a\u{85}b", "a\u{202e}b", "a\u{200b}b", "a\u{feff}b", "a".repeat(33)?] {
    assert wifi.hex_of(name) is Err(_), name
    assert wifi.name_of(bytes.from_text(name).hex()) == null, name
  }
  for hex in ["ff61", "6", "zz", "61 62", "6A"] { assert wifi.name_of(hex) == null, hex }
}

test test_the_configuration_keeps_what_it_does_not_know [error] {
  let text = "# by hand\nctrl_interface=/run/wpa_supplicant\nnetwork={\n\tssid=\"Büro\"\n\teap=TLS\n\tpriority=4\n}\ncountry=DE\n"
  let parsed = wifi.parse_config(text)
  assert [network.ssid for network in parsed.networks] == [wifi.hex_of("Büro")?]
  let added = wifi.render_config(wifi.with_network(parsed, wifi.hex_of("home")?, KEY))
  assert "\teap=TLS" in added.lines() and "country=DE" in added.lines() and "# by hand" in added.lines()
  assert wifi.render_config(wifi.without(wifi.parse_config(added), wifi.hex_of("home")?)) == "# by hand\nctrl_interface=/run/wpa_supplicant\ncountry=DE\nnetwork={\n\tssid=\"Büro\"\n\teap=TLS\n\tpriority=4\n}\n"
}

test test_the_network_joined_last_comes_first [error] {
  let home = wifi.hex_of("home")?
  let work = wifi.hex_of("work")?
  let both = wifi.with_network(wifi.with_network(EMPTY, home, KEY), work, null)
  let again = wifi.parse_config(wifi.render_config(wifi.preferred(both, home)))
  let first = again.networks |> sort-by .priority |> collect
  assert [network.ssid for network in first] == [work, home]
  assert wifi.render_config(again).split(KEY).len() == 2, "the key is there once"
  assert wifi.without(again, home).networks.len() == 1 and KEY not in wifi.render_config(wifi.without(again, home))
}

test test_a_saved_network_does_not_lose_its_protection [error] {
  let saved = wifi.joined(EMPTY, in_range("home", .Password)?, KEY)?
  assert wifi.joined(saved, in_range("home", .Open)?, null) is Err(_), "an open network with the name of a saved one"
  assert wifi.joined(saved, in_range("home", .Password)?, null) is Ok(_)
  assert wifi.joined(EMPTY, in_range("home", .Password)?, null) is Err(_)
  assert wifi.joined(EMPTY, in_range("home", .Open)?, KEY) is Err(_)
  assert wifi.joined(EMPTY, in_range("home", .Other)?, KEY) is Err(_)
  let open = wifi.joined(EMPTY, in_range("cafe", .Open)?, null)?
  assert wifi.joined(open, in_range("cafe", .Open)?, null) is Ok(_)
}

test test_an_answer_of_the_supplicant_becomes_a_network [error] {
  let name = bytes.from_text("home").hex()
  let answer = f"id=3\nbssid=02:00:00:00:01:00\nlevel=-61\nie=0104aabbccdd0004{name}030101\nssid=home\n"
  let expected = [
    {flags: "[WPA2-PSK-CCMP][ESS]", protection: wifi.Password},
    {flags: "[WPA2-PSK+SAE-CCMP][ESS]", protection: wifi.Password},
    {flags: "[WPA2-SAE-CCMP][ESS]", protection: wifi.Other},
    {flags: "[WPA2-EAP-CCMP][ESS]", protection: wifi.Other},
    {flags: "[WPA-PSK-TKIP][ESS]", protection: wifi.Other},
    {flags: "[WEP][ESS]", protection: wifi.Other},
    {flags: "[ESS]", protection: wifi.Open},
  ]
  for case in expected {
    let found = wifi.parse_network(f"{answer}flags={case.flags}\n")
    assert found != null and found.ssid == name and found.signal == -61 and found.protection == case.protection, case.flags
  }
  assert wifi.parse_network(f"{answer}age=3\nflags=[ESS]\n") != null and wifi.parse_network(f"{answer}age=30\nflags=[ESS]\n") == null
  assert wifi.parse_network(f"id=7\n{answer}age=30\nflags=[ESS]\n", "7") != null and wifi.parse_network(f"id=7\n{answer}age=30\nflags=[ESS]\n", "8") == null
  for elements in ["0000", "0004000000000301", "0020aa", "00", ""] {
    assert wifi.parse_network(f"id=1\nlevel=-50\nie={elements}\nflags=[ESS]\n") == null, elements
  }
}

test test_only_the_proof_has_simulated_radios [fs, error] {
  for arch in ["x86_64", "aarch64"] {
    let fragment = fp"packages/linux/files/config/{arch}/base-{arch}.fragment".read_text()?.lines() |> collect
    assert "# CONFIG_MAC80211_HWSIM is not set" in fragment and "CONFIG_MAC80211=y" in fragment, arch
  }
  for entry in fs.children(p"profiles")? {
    continue unless entry.name.ends_with(".xsh")
    let text = entry.path.read_text()?
    assert "linux-hwsim" not in text and "wpa_supplicant-ap" not in text, entry.name
  }
}

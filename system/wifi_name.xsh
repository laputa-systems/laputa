##! Canonical Workstation SSID conversion for the standalone station.
const NAME_BYTES = 32
const HEX = "0123456789abcdef"
## The text that HEX stands for, or null when it isn't a name that a person can type and read: UTF-8 without control or invisible characters.
export pure name_of(hex: Str) -> Str? {
  return null unless rx"^([0-9a-f]{2}){1,32}$".matches(hex)
  let digits = [HEX.find(hex[at..at + 1]) ?? 0 for at in range(hex.byte_len())]
  guard let raw = bytes.from_ints([digits[at * 2] * 16 + digits[at * 2 + 1] for at in range(digits.len() / 2)]) else { return null }
  guard let text = raw.utf8() else { return null }
  if is_name(text) { text } else { null }
}

pure is_name(text: Str) -> Bool {
  text.trim() == text and text != "" and text.byte_len() <= NAME_BYTES and ! rx"[\x00-\x1f\x7f]|\u{ad}|\u{61c}|[\u{80}-\u{9f}]|[\u{200b}-\u{200f}]|[\u{2028}-\u{202e}]|[\u{2060}-\u{206f}]|\u{feff}".matches(text)
}

## The hex of NAME, which has to be a name that `name_of` gives back.
export pure hex_of(name: Str) -> Result[Str, Error] {
  guard is_name(name) else { fail "a network's name has 1 to 32 bytes and no control characters" }
  bytes.from_text(name).hex()
}

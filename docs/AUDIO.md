# Desktop sound

The `qemu-tinyland-audio` proof profile experiments with the separate
`laputa-audio-native` package. It retains ALSA's shared mix, moves it through
one confined XSH service, and uses `volume` for the volume keys. Its saved
levels are in `/var/lib/laputa-audio/levels.json`; it does not migrate or
delete the existing `/var/lib/alsa/asound.state`. The Workstation still uses
`laputa-audio` as described below. The two packages install the same paths and
must not be installed together.

The `laputa-audio` package lets several programs play and record at once, keeps
one volume for all of them, and moves the sound when a USB card comes or goes.
Add it to a profile's package roots; `alsa-lib` and `alsa-utils-minimal` come
with it.

## How a sound travels

```text
programs -> default (dmix) -> Loopback card -> alsaloop -> Master volume -> the card in use
programs <- default (dsnoop) <------------------------------------------ the microphone in use
```

- Programs open the ALSA device `default`. alsa-lib mixes them in their own
  processes, through shared memory, into the kernel's `snd-aloop` card.
  `/etc/asound.conf` defines this.
- `alsaloop`, from alsa-utils, copies the mix to the real card. It steers the
  loopback card's clock to the real card's, so nothing is resampled. While no
  program plays it has stopped the real card and waits.
- The loopback card never disappears. When a USB card is pulled, programs keep
  playing and `alsaloop` starts again on another card.
- Recording goes to the microphone directly, so that it is open only while a
  program records.

The `audio` service (`/usr/lib/laputa-audio/audio.xsh`) looks for a changed
card list twice a second and starts `alsaloop` again as soon as it exits. It
plays to the USB card that was added last, then to the first built-in device,
and to HDMI only when nothing else can play. It chooses the microphone the same
way and writes it to `/run/laputa-audio/capture.conf`, which programs read each
time they open `default`.

## Volume

`amixer sset Master 5%+`, `5%-` and `toggle` change the volume of every program.
`Master` belongs to the loopback card, so it stays the same when the card in use
changes. A Tinyland desktop binds the keys in its configuration:

```text
bind volumeup spawn /usr/bin/amixer -q sset Master 5%+
bind volumedown spawn /usr/bin/amixer -q sset Master 5%-
bind mute spawn /usr/bin/amixer -q sset Master toggle
```

The `audio-levels` service saves the levels of every card to
`/var/lib/alsa/asound.state` within 15 seconds of a change and once more when the
system stops. The `audio` service restores a card's levels when the card
appears; a card without saved levels gets alsactl's defaults. Those set a `Master`
control of the card itself to -20 dB, below the shared volume. If a laptop is too
quiet at 100%, raise it once with `amixer -c CARD sset Master 0dB`.

## Why there is no sound server

The mixer had to let several programs play and record, follow a USB card, and
work for Chromium's audio sandbox and for Play, with the least C to carry.
Lines are of `.c` and `.h` files in the releases compared on 2026-12-23.

| | dmix alone on the real card | sndiod 1.10.0 | PipeWire 1.4.9 + WirePlumber 0.5.12 | dmix + `snd-aloop` + `alsaloop` (chosen) |
| --- | --- | --- | --- | --- |
| C added to the system | none | 25,204 lines | 384,728 + 59,247 lines, GLib and Lua | `alsaloop`, 3,697 lines, and `aloop.c`, 1,927 lines |
| New upstream | none | one, and an alsa-lib plugin for ALSA programs | two and their libraries | none: both are in the pinned alsa-utils and kernel |
| Pulling the card in use | programs get `ENODEV` and stop | the server can move to another device | handled | programs keep playing |
| Chromium and Play connect | directly | through the plugin | through its ALSA plugin | directly |
| One volume for everything | no | yes | yes | yes |

- An owned daemon would repeat what `alsaloop` does and add a protocol and an
  alsa-lib plugin for programs that only speak ALSA.
- Chromium's audio sandbox lets a program read `/etc/asound.conf`,
  `/usr/share/alsa` and `/dev/snd`, but not `/run`. The microphone route is
  therefore a link under `/usr/share/alsa`.

## Cost

- The path from the mix to the card holds 60 ms (`pump_latency_us` in
  `audio.xsh`). A program does not see this delay, so video runs 60 ms ahead of
  its sound. A lower value left gaps in the virtual machine.
- `alsaloop` runs with round-robin real-time priority. It used no measurable
  CPU time while idle and 10 to 50 ms in five seconds of playing (x86_64 guest).

## Limits

- The loopback card is card 0 in every kernel Laputa builds. A program that opens
  `default` without `laputa-audio` installed plays into it and is not heard.
- The mix is 48 kHz, 32-bit stereo.
- Programs of one user share the mix; its shared memory is closed to other
  users.
- Chromium's sandbox allows the System V shared memory that dmix needs on x86_64
  only. Sound from a sandboxed browser on aarch64 is untested and likely to fail.
- Echo cancellation, Bluetooth and per-program volume are absent.
- A USB card and QEMU's virtio card played without a gap. QEMU's HD Audio card
  had gaps of up to 60 ms under the same settings, probably because its emulated
  position moves in bursts, so the drill records the virtio card. No physical card
  has been tested.

## Proof

```sh
xsh laputa.xsh -- build qemu-tinyland-audio
xsh tests/integration/audio_guest.xsh
```

The experimental native-audio drill needs KVM, and boots the image twice on one disk. It plays a 440 Hz tone
with `aplay` and a 1000 Hz tone with Play's player and requires both in every
fifth of a second that QEMU recorded. It presses the volume and mute keys on the
virtual keyboard, plugs and pulls a USB sound card while both programs play, runs
two recorders at once, kills the `audio` service, and checks that the reboot kept the
volume. QEMU's microphone is silent, so a second cable of the loopback card
supplies the tone that proves recorded samples are right.

During the mix the guest also generates a video with FFmpeg and renders it
with Play through Vulkan and Wayland.
The workload must finish successfully while both audio players remain alive;
the host applies the same minimum level to both tones over that whole interval.
The audio service must report no underruns.

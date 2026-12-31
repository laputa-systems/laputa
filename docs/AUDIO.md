# Desktop sound

The `laputa-audio` package lets several programs play and record at once, keeps
one volume for all of them, and moves the sound when a USB card comes or goes.
Add it to a profile's package roots; `alsa-lib` comes with it. It needs no
program from alsa-utils.

## How a sound travels

```text
programs -> default (dmix) ------------------> Loopback card, channel 7 ------> audio service -> the card in use
programs that open the first card themselves -> Loopback card, channels 0 to 6 -^
programs <- default (dsnoop) <-------------------------------------------------- the microphone in use
```

- Programs open the ALSA device `default`. alsa-lib mixes them in their own
  processes, through shared memory, into the kernel's `snd-aloop` card.
  `/etc/asound.conf` defines this.
- Play uses the kernel's sound devices without alsa-lib, so it opens the first
  one, which is the loopback card. The kernel gives it the lowest free channel.
  The service has the other end of every channel set up for 48 kHz, 32-bit stereo,
  so a program can open its end only in that format.
- The `audio` service (`/usr/lib/laputa-audio/audio.xsh`) adds the channels,
  applies the volume, and writes the result to the real card. It steers the
  loopback card's clock to the real card's, so nothing is resampled. A quarter of a
  second after the last program stops, it closes the real card and waits.
- The loopback card never disappears. When a USB card is pulled, programs keep
  playing and the service goes on with another card.
- Recording goes to the microphone directly, so that it is open only while a
  program records.

The service looks for a changed card list twice a second. It plays to the USB card
that was added last, then to the first built-in device, and to HDMI only when
nothing else can play. It chooses the microphone the same way and writes it to
`/run/laputa-audio/capture.conf`, which programs read each time they open
`default`.

The service is an XSH program that speaks to `/dev/snd` with `ioctl`. It is
confined to `/dev/snd` and its own state, and has no network.

## Volume

`volume +5%`, `volume -5%` and `volume mute` change the volume of every program,
and `volume` prints it. The volume is a control named `Master` on the loopback
card, so it stays the same when the card in use changes, and a mixer of alsa-utils
or the desktop's bar can read it. A Tinyland desktop binds the keys in its
configuration:

```text
bind volumeup spawn /usr/bin/volume +5%
bind volumedown spawn /usr/bin/volume -5%
bind mute spawn /usr/bin/volume mute
```

The service saves the levels of every card to `/var/lib/laputa-audio/levels.json`
within 11 seconds of a change and once more when the system stops, and restores a
card's levels when the card appears. `volume save` does the saving in a process of
its own, so that a slow disk does not hold up the sound. It sets a card without saved levels to 0 dB.
Levels that alsactl saved in `/var/lib/alsa/asound.state` are not read.

## Why there is no sound server

The mixer had to let several programs play and record, follow a USB card, and
work for Chromium's audio sandbox and for Play, with the least C to carry.
Lines are of `.c` and `.h` files in the releases compared on 2026-12-23.

| | dmix alone on the real card | sndiod 1.10.0 | PipeWire 1.4.9 + WirePlumber 0.5.12 | dmix + `snd-aloop` + the `audio` service (chosen) |
| --- | --- | --- | --- | --- |
| C added to the system | none | 25,204 lines | 384,728 + 59,247 lines, GLib and Lua | `aloop.c`, 1,927 lines, in the kernel |
| New upstream | none | one, and an alsa-lib plugin for ALSA programs | two and their libraries | none |
| Pulling the card in use | programs get `ENODEV` and stop | the server can move to another device | handled | programs keep playing |
| Chromium and Play connect | directly | through the plugin | through its ALSA plugin | directly |
| One volume for everything | no | yes | yes | yes |

- A sound server adds a protocol, and an alsa-lib plugin for programs that only
  speak ALSA. The service speaks ALSA on both sides.
- Chromium's audio sandbox lets a program read `/etc/asound.conf`,
  `/usr/share/alsa` and `/dev/snd`, but not `/run`. The microphone route is
  therefore a link under `/usr/share/alsa`.

## Cost

- The path from the mix to the card holds 60 ms (`LATENCY` in `speaker.xsh`). A
  program does not see this delay, so video runs 60 ms ahead of its sound. A lower
  value left gaps in the virtual machine. A program that opens the card itself is
  one period, 10 ms, later.
- When the service is held up for longer than that, the card runs dry and the gap is
  heard. The service then drops the sound that is too late, so the delay stays at
  60 ms, and writes `ran out of sound` to its log.
- The service runs with round-robin real-time priority. It used no measurable CPU
  time while idle, 180 ms in five seconds of playing two programs, and 11 MiB of
  memory (x86_64 guest).

## Limits

- The loopback card is card 0 in every kernel Laputa builds. A program that opens
  `default` without `laputa-audio` installed plays into it and is not heard.
- The mix is 48 kHz, 32-bit stereo.
- The `laputa` group, which also has the sound devices, shares the mix with
  root; its shared memory is closed to other users.
- A program that opened a channel in another format while the service was not
  running is not heard until it opens the card again.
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

The drill needs KVM or, on an arm64 Mac, HVF, and boots the image twice on one disk. It plays a 440 Hz tone
with `aplay` and a 1000 Hz tone with Play's player and requires both in every
fifth of a second that QEMU recorded. It presses the volume and mute keys on the
virtual keyboard, plugs and pulls a USB sound card while both programs play, runs
two recorders at once, kills the `audio` service, and checks that the reboot kept the
volume. QEMU's microphone is silent, so a cable of the loopback card, used backwards,
supplies the tone that proves recorded samples are right.

During the mix the guest also generates a video with FFmpeg and renders it
with Play through Vulkan and Wayland.
The workload must finish successfully while both audio players remain alive;
the host applies the same minimum level to both tones over that whole interval.
The audio service must report no underruns.

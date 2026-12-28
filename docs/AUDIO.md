# Desktop sound

The `laputa-audio` package lets several programs play and record at once, keeps
one volume for all of them, and moves the sound when a USB card comes or goes.
Add it to a profile's package roots; `alsa-lib`, which programs use, comes with
it.

## Service access

The audio service needs the xinit confinement support from Laputa #213.
It reads programs under `/usr`, ALSA information under `/proc/asound` and
the kernel random source used for temporary names. It can write only to
`/dev/snd`, `/run/laputa-audio` and `/var/lib/laputa-audio`. It can open
only Unix sockets. The package creates the state directory before the
first start. A missing path or unsupported kernel prevents startup.

The supervisor removes the readiness file during shutdown. Its hook runs
`volume save` with the same restrictions as the service. The guest checks
the privilege and syscall filters at boot and after killing the service.

## How a sound travels

```text
programs -> volume -> default (dmix) -> Loopback card -> audio service -> the card in use
programs <----------- default (dsnoop) <-------------------------- the microphone in use
```

- Programs open the ALSA device `default`. alsa-lib applies the volume and mixes
  them in their own processes, through shared memory, into the kernel's
  `snd-aloop` card. `/etc/asound.conf` defines this.
- The `audio` service copies the mix to the real card. When a card accepts
  only part of a block, the service keeps the remainder in the card's sample
  format and waits for the card to become writable before reading more mix.
  It still handles controls while waiting. Closing a card discards its pending
  bytes so they cannot reach another device. Once a second it corrects
  the loopback card's clock so that both run equally fast, and nothing is
  resampled. A quarter of a second after the last program stopped it closes the
  real card and waits.
- The loopback card never disappears. When a USB card is pulled, programs keep
  playing, and the service goes on with another card.
- Recording goes to the microphone directly, so that it is open only while a
  program records.

The service is `/usr/lib/laputa-audio/audio.xsh`, one XSH process that speaks to
the kernel itself: `sound.xsh` has the kernel's interface, `speaker.xsh` the way
to the card, `levels.xsh` the volume and the saved levels, and `route.xsh` the
choice of cards. It looks for a changed card list twice a second. It plays to the
USB card that was added last, then to the first built-in device, and to HDMI only
when nothing else can play. It chooses the microphone the same way and writes it
to `/run/laputa-audio/capture.conf`, which programs read each time they open
`default`.

## Volume

```sh
volume          # prints "60% on" or "60% muted"
volume 35%      # also +5% and -5%
volume mute     # and again to end it
```

The volume belongs to the loopback card, as its control `Master`, so it stays the
same when the card in use changes. The first start of a system sets it to 60%,
which is -20 dB. A Tinyland desktop binds the keys in its configuration:

```text
bind volumeup spawn /usr/bin/volume +5%
bind volumedown spawn /usr/bin/volume -5%
bind mute spawn /usr/bin/volume mute
```

The service saves the levels of every card to
`/var/lib/laputa-audio/levels.json` ten seconds after a change and once more when
the system stops, and restores a card's levels when the card appears. A card
without saved levels gets its outputs and its microphone opened at 0 dB, so that
the shared volume is the only one that matters.

## Why there is no sound server

The mixer had to let several programs play and record, follow a USB card, and
work for Chromium's audio sandbox and for Play, with the least C to carry.
Lines are of `.c` and `.h` files in the releases compared on 2026-12-23.

| | dmix alone on the real card | sndiod 1.10.0 | PipeWire 1.4.9 + WirePlumber 0.5.12 | dmix + `snd-aloop` + the service (chosen) |
| --- | --- | --- | --- | --- |
| C added to the system | none | 25,204 lines | 384,728 + 59,247 lines, GLib and Lua | `aloop.c`, 1,927 lines |
| New upstream | none | one, and an alsa-lib plugin for ALSA programs | two and their libraries | none: it is in the pinned kernel |
| Pulling the card in use | programs get `ENODEV` and stop | the server can move to another device | handled | programs keep playing |
| Chromium and Play connect | directly | through the plugin | through its ALSA plugin | directly |
| One volume for everything | no | yes | yes | yes |

- An owned sound server would add a protocol, and an alsa-lib plugin for programs
  that only speak ALSA. The service has neither: it only moves the finished mix.
- Chromium's audio sandbox lets a program read `/etc/asound.conf`,
  `/usr/share/alsa` and `/dev/snd`, but not `/run`. The microphone route is
  therefore a link under `/usr/share/alsa`.

## Cost

- The path from the mix to the card holds 60 ms (`LATENCY` in `speaker.xsh`). A
  program does not see this delay, so video runs 60 ms ahead of its sound. A lower
  value left gaps in the virtual machine.
- The service runs with round-robin real-time priority. In an x86_64 guest it took
  2% of a core while playing on a card with 32-bit samples, 8% on a USB card with
  16-bit samples, whose every sample has to be shortened, and nothing measurable
  while idle. It holds 10 MiB (PSS).

## Limits

- The loopback card is card 0 in every kernel Laputa builds. A program that opens
  `default` without `laputa-audio` installed plays into it and is not heard.
- The mix is 48 kHz, 32-bit stereo. A card that does not take 48 kHz is not used.
- Programs of one user share the mix; its shared memory is closed to other
  users.
- Chromium's sandbox allows the System V shared memory that dmix needs on x86_64
  only. Sound from a sandboxed browser on aarch64 is untested and likely to fail.
- Cards that need ALSA's use case profiles (UCM) to be heard, as some laptops with
  digital signal processors do, are not set up.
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

The drill needs KVM, and boots the image twice on one disk. It plays a 440 Hz tone
with `aplay` and a 1000 Hz tone with Play's player and requires both in every
fifth of a second that QEMU recorded. It presses the volume and mute keys on the
virtual keyboard, plugs and pulls a USB sound card while both programs play, runs
two recorders at once, kills the `audio` service, and checks that the reboot kept the
volume. QEMU's microphone is silent, so a second cable of the loopback card
supplies the tone that proves recorded samples are right.

On a low tone, the host reports its worst 200 ms window as a half-open
interval of absolute frame numbers in the named WAV file. It also reports
the longest consecutive run of zero left-channel samples in that window.
Compare these with player underruns in the console. A quiet interval can
locate a gap but cannot establish which device, player or capture stage
caused it. The recording remains the acceptance check even when the guest
reports success.

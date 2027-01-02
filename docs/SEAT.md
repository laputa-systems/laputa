# Seat service

The compositor runs as the desktop user, who can open neither the screen nor the input devices. The `seat` service opens them
as root, passes the open descriptors over `/run/seatd.sock`, and takes them back when another client gets the seat. The program
is [`packages/laputa-seat`](../packages/laputa-seat), and it needs no native code of its own.

## What it lends

| Device | Name | Taken back by |
|---|---|---|
| Screen | `/dev/dri/cardN` | dropping the DRM master |
| Input device | `/dev/input/eventN` | revoking the descriptor, for good |

A client gets a device only by the name that the kernel gave it, with no link on the way, and only if the node has that kind's
major number. Every other path is refused with `ENOENT`. Render nodes need no seat: the `render` policy of the
[device service](CORE-INFRASTRUCTURE.md#boot-device-policy) opens them to the desktop.

The client keeps its descriptor after the service took a device back. Reading a revoked input device then fails with `ENODEV`, and
drawing fails without the master. The service gives out a screen only after it acquires the master. On an unexpected
revocation failure it retains the descriptor and retries from the event loop. The old client may still have access.
No waiting client gets the seat until every outstanding revocation succeeds. The service still answers other requests.
After all devices are withdrawn and the client is told to stop, the service waits at least five seconds for its acknowledgement.
It can then grant the seat to a waiting client. An acknowledgement that arrives later is still accepted, and gives the client the seat again if nobody has it by then.
An unplugged input device and a primary DRM file that has already dropped the master need no further revocation.
The [guest proof](../guest/qemu-tinyland-ghostty-proof.xsh) keeps both descriptors open through a handoff and checks
that a second file cannot claim the screen while either client owns it.

## Who may ask

The socket belongs to the group `seat` and nobody else can open it. Every member can ask for the seat, and the one that is active
has the screen and the keyboard. So the desktop user's own programs can wait for the seat and get it when the compositor
ends. They could also have ended the compositor or read its memory, since they run as the same user: the service separates that
user from root, not the user's programs from each other.

The service writes the process ID of the active client to `/run/seatd.sock.holder`, which only root reads, and empties the
file when nobody has the seat. The launcher's power entries use it to serve only the user at the screen.

A client that breaks the protocol, does not read its answers, or asks for a second seat is disconnected, and its devices are taken
back. The kernel refuses descriptors that a client sends along. When there are 16 clients, the process that has the most of them loses one to make room for the next: one without a seat before one that waits, and never the active one.
Each message is in the log at once. Clients can cause 50 lines in a minute, and 50 more about devices that do not open; the service counts the rest. A handoff that is retried says each problem once.

## Protocol

The messages are those of seatd 0.9.3, which Tinyland speaks: a word and a length of 16 bits each, then the body, in the byte order of the
machine. A device's descriptor comes with the answer that names it. [The tests](../tests/system/seat.xsh) hold the transcripts of the
Rust daemon used as the compatibility reference.

## Virtual consoles

By default, sessions are only numbers, and Ctrl+Alt+Fn does nothing. When `/etc/laputa/seat-follows-consoles` exists as the
service starts, a client belongs to the console that is shown when it takes the seat. The kernel then stops drawing on that
console and reading its keys, and asks the service before it shows another one.

## When something ends

- **The compositor ends:** the service takes its devices back, gives its console back to the kernel, and lets the newest waiting client begin.
- **The service is stopped:** the service attempts to revoke all remaining devices and removes the socket. An outstanding kernel refusal at exit has the same limitation as a killed service.
- **The service is killed:** nothing is taken back. Tinyland notices that the connection is gone and ends, and that releases
  the screen. Another client could go on using its devices. xinit starts the service again after a second; it removes the socket that was left behind. A lock on `/run/seatd.sock.lock`
  keeps a second service from doing that while the first one runs.

# LAP-256: Distribute releases and packages from static storage

Status: accepted on 2026-12-30 with the owner's decisions listed at the end

## Summary

An installed Laputa updates by whole root images. Laputa will publish each release as a signed head
and a few immutable files in object storage. The client reads the head, downloads **one delta pack**
made for the image it already has, rebuilds the new image, checks its SHA-256 and hands it to
the existing activation. A usual update is two HTTP requests. There is no server to run.

Builders use the same storage to fetch packages, with one signed catalog and one file per package.

## Motivation

- **The registry is down.** On 2026-12-30 `laputa.17166969.xyz` answered HTTP 530 on every path. The
  origin host had been offline for 59 days and nothing reported it. Each download depends on a
  tunnel, a VM, a Rust server, SQLite and a storage bucket.
- **Installed machines have no update source.** `laputa-generation activate` takes a local directory. Nothing downloads one.
- **Packages are the wrong unit for updates.** A new dependency gives every dependent a new artifact
  key, so an update by whole packages transfers hundreds of megabytes whose contents didn't change.

## Measurements

The corpus is eight real x86_64 `qemu-workstation` generations built between 2026-12-23 and
2026-12-30, each about 3.0 GB. They come from development branches, so their steps may be larger than those of
a maintained release line. Sizes are in MB (10^6 bytes).

| Step | Whole packages, gzip (today) | Whole packages, zstd 6 | Changed files, zstd 6 | FastCDC chunks (256 KiB), zstd 6 |
| --- | ---: | ---: | ---: | ---: |
| 0 to 1 | 772.6 | 614.0 | 115.6 | 119.7 |
| 1 to 2 | 23.3 | 20.7 | 0.1 | 0.2 |
| 2 to 3 | 528.4 | 439.1 | 54.0 | 52.8 |
| 3 to 4 | 681.9 | 541.5 | 48.9 | 47.5 |
| 4 to 5 | 67.3 | 48.7 | 57.5 | 61.4 |
| 5 to 6 | 52.7 | 37.9 | 44.1 | 47.4 |
| 6 to 7 | 39.4 | 31.3 | 32.7 | 35.5 |
| Total | 2,165.6 | 1,733.2 | 352.9 | 364.5 |

Changed files total 300.5 MB at level 19.

The next table measures delta packs that a Python prototype made between root images, at level 19.
Two images were no longer available, so step 1 to 3 replaces two steps, and
generation 7 is a later build of the same branch.

| Step | Image pack | Changed kernel | Total |
| --- | ---: | ---: | ---: |
| 0 to 1 | 39.06 | 10.90 | 49.95 |
| 1 to 3 | 4.95 | none | 4.95 |
| 3 to 4 | 2.06 | none | 2.06 |
| 4 to 5 | 25.20 | none | 25.20 |
| 5 to 6 | 12.48 | none | 12.48 |
| 6 to 7 | 23.73 | none | 23.73 |
| All steps | 107.48 | 10.90 | 118.37 |
| 0 to 7 directly | 40.69 | 10.90 | 51.59 |
| 3 to 7 directly | 37.83 | none | 37.83 |

- **Image deltas transfer 118 MB** where today's packages transfer 2,166 MB and changed files 301 MB.

- **The prototype rebuilt every image bit for bit** on a development host with XFS.
- **A direct delta beats a chain:** 51.59 MB from 0 to 7, against 118.37 MB through every step.
- **A changed kernel costs about 11 MB**, because the kernel image is already compressed.
- **A full image is about 635 MB:** 622.6 MB of file contents at level 19 and 12 MB of filesystem
  metadata. Level 6 gives 722 MB for the contents.
- **Content-defined chunks save nothing** over whole changed files, at 64 KiB, 256 KiB or 1 MiB.
- **Most new package keys name old bytes.** Of 145 changed artifact keys, 75 had new payload bytes.
  Naming payloads by their content reduces 2,166 MB of gzip payloads to 592 MB.

`system/update_pack.xsh` then made packs from the same releases within the smaller frame limits below, and applied them with XSH on the same host:

| Step | Prototype, MB | XSH pack, MB | Time to apply, s | Peak memory to apply, MiB |
| --- | ---: | ---: | ---: | ---: |
| 0 to 1 | 49.95 | 33.62 | 5 | 187 |
| 1 to 3 | 4.95 | 1.02 | 20 | 154 |
| 4 to 5 | 25.20 | 25.70 | 30 | 180 |
| 5 to 6 | 12.48 | 13.70 | 25 | 178 |
| 6 to 7 | 23.73 | 24.09 | 10 | 178 |
| 0 to 7 directly | 51.59 | 50.93 | 35 | 177 |
| full pack of 7 | not made | 632.71 | 33 | 103 |

Each pack rebuilt the root image, kernel and receipt with the published digests. The times include other
work on the host, so they only show the order of size. Installed hardware and a real network are not
measured yet.

## Design

### Storage

Everything lives in one public bucket, served at the existing domain.

| Path | Content | Changes |
| --- | --- | --- |
| `/v3/heads/<name>-<arch>` | A signed head: `stable`, `candidate` or `packages` | Replaced by each publication |
| `/v3/objects/<sha256>` | Packs, catalogs, package payloads, metadata, proofs, sources, installer media, earlier heads | Never |

An object's name is the full SHA-256 of its stored bytes. A bucket lock refuses to overwrite or
delete objects for their first 90 days, even with the publisher's credential. `/` shows a static page that
the publisher generates.

**Zstandard is the only compression.** The publisher uses level 19, because it compresses once.

### What a release is

A release is what activation retains on the state partition, in `generations/images/<id>`:

- the bare root filesystem image, before it is grown
- the kernel
- `generation.json`

Its identity is the installed generation ID, which covers all three. **`disk.img` is not part of it.** That file adds a
partition table and a boot partition that installed machines drop, so no machine has it as a base. The
root slots can't be a base either, because activation grows them.

### Heads

A head is one file: a payload, its signature and the key statement. The payload is a string inside the file, and nothing reads it before both signatures are verified. The file is replaced in one conditional write (`If-Match`). Today the snapshot and
its signature are two objects, so a reader can see a mismatched pair.

A release head names:

- the protocol version, repository, head name and architecture
- the key epoch, the serial of this head, its issue time and its expiry time
- one or more releases, newest first

For each release it gives:

- the generation ID, and the digest and size of each file
- the state format and the client version that it needs
- the full pack: its parts with digests and sizes
- the delta packs: for each, the base generation ID, and the digest and size of the pack

It is a few kilobytes. The present limit of 4,096 bytes for snapshot metadata grows to 64 KiB.

- **The serial orders heads. The generation ID identifies releases.** A head must be signed again before it expires, so a new serial
  can name the same release. The client then reports that it is up to date.
- **The client takes the newest release that it can install.** An old machine finds an intermediate release in the same
  head when the newest one needs a newer client or another state format.
- **Packages have their own head**, so publishing a package doesn't sign the operating system again.
- **Validity is at most 90 days.** An expired or unreachable head stops updates and nothing else. Boot, rollback and
  confirmation never read it.

### Keys

Two levels, so that a stolen or lost release key can be replaced on every machine without a new image.

- **Two root keys stay offline.** Their public halves are in each image under `/usr/lib`. They can't be in `/etc`, because `/etc` is on the
  state partition and a new image never changes it. Either key is enough. The second one is the backup.
- **A release key signs heads.** It stays on the owner's machine and never enters CI. A short statement names it together with a
  key epoch. A root key signs the statement, and each head carries it.
- **The storage credential** can write to the bucket and can't make a client accept anything.

The client accepts a head whose statement a root key signed and whose payload that release key signed. It stores the highest
(epoch, serial) pair it accepted and refuses a lower one. An equal pair must have equal content.

**After a stolen release key**, revoke the storage credentials, then sign a statement with a new key and the next epoch.
The new epoch starts a new series of serials, so the thief can't block updates with a very high serial. Machines that see the new head refuse
the old key from then on.

This is the part of The Update Framework that one person can operate. A threshold of several root keys adds nothing while one
person holds them all. A signature list allows a threshold later without a new format. Each key and signature names its algorithm, so a later
change of algorithm ([LAP-112](LAP-112-signing-migration.md)) can use a new statement and epoch.

### Packs

A pack is a recipe followed by independent zstd frames. It produces the files of one release.

- The recipe lists the output files with their digests, the ranges to copy from the base files, and
  for each frame the base ranges it uses as its prefix and the output ranges it fills. Everything else is zero.
- A frame uses at most 32 MiB of base data and gives at most 16 MiB of output. Its window is no larger than the two together. The client refuses
  a recipe that exceeds these limits, overlaps or leaves the files.
- A base is the root image and the kernel. Activation doesn't keep `generation.json`, so a pack carries it whole.
- A **delta pack** has a base generation. The publisher makes one from each of the last eight releases.
- A **full pack** has no base. It is split into parts of at most 256 MiB, below the 512 MB limit
  that Cloudflare caches on its Free plan.

Copied ranges are aligned to filesystem blocks. State is XFS, so a copy can share the blocks of the retained
image instead of writing them again.

The publisher chooses the prefix of each frame. It reads both filesystems and pairs a changed
file with its earlier version. The client knows nothing about packages, files or ext4.

### The client

`laputa-update` does five things:

1. **Check.** Read the head, which has at most 64 KiB. The client keeps no copy of it: a cached one with a forged `ETag` could outlive an attack.
2. **Ask activation first.** Before any download, run its checks: no pending generation, files saved outside the kept folders, firmware variables and
   free space. Stop with its message.
3. **Fetch.** If a delta exists for the running generation and its retained files have
   the expected digests, download that pack. Otherwise download the parts of the full pack.
4. **Rebuild** in `generations/update/`, and check the digest of each file. This directory has its own lock and holds one download. It is separate from
   `generations/images/`, because activation removes unknown entries there.
5. **Activate.** Activation gets an entry point that takes a bare root image. It moves the image into place, writes the other root slot and boots it once.

| Case | Requests |
| --- | ---: |
| No update | 1 |
| Update from one of the last eight releases | 2 |
| First download, or an older or damaged base | 4 |

- After an interruption the client asks for the rest of the file with one range request.
- It tries five times with increasing, randomized waits and honors `Retry-After`. Each try has a minute, and a second more for each 128 KiB that is missing. The next try goes on with the part that is there.
- It tries the second copy when the first one is unreachable **or fails verification**. An older serial there counts as no update.
- The first copy whose head is acceptable decides. If an attacker holds back that copy only, machines learn of a new release when the old head expires.
- It records a release only after the firmware was told to start it, so an interrupted installation stays on offer.
- It records a generation that failed to boot or that the user rolled back. It doesn't offer that one again unless the user names it.
- A timer may check for updates. Installing one stays a command, and so does `confirm`. `confirm` runs `laputa-update verify` and warns when the running
  generation can't use the head that it reads. The two are separate programs, so a broken client can't stop a rollback.

XSH has HTTP/2, streaming bodies, positional writes, Ed25519, SHA-256 and zstd. **It lacks zstd compression and decompression with a
raw prefix**, which is one addition to its codec crate.

### Packages for builders

`pm` reads the `packages` head, then the catalog, then the payloads that its plan lacks: one request
each, eight at a time.

- The catalog is one compressed file for each architecture. A row holds the name, version, artifact and
  proof keys, the payload's tar digest, and the digest and size of each stored object. Planning needs no other request.
- A payload becomes `tar.zst`. When a new artifact key has the tar digest of a published payload, the
  row names the existing object. Neither side transfers it again.
- Artifact keys, plans, proofs and the local store keep their meaning.

Package payloads get no deltas, because a builder often lacks the previous payload.

### Hosting and abuse

The bucket is attached to the domain directly, with no worker, tunnel or VM. The rules are declared in the `iac` repository.

- **Firewall rules** accept `GET` and `HEAD` for the two path shapes and `/`, and refuse every query string,
  so a request can't bypass the cache.
- **Cache:** objects for a year. Heads are always revalidated.
- **Rate limit:** start at 300 requests in 10 seconds for one address, blocked for 10 seconds. The Free plan allows this
  one rule and no longer block. An update needs at most four requests and a cold builder about 70.
- **No CAPTCHA or browser challenge**, because the clients are programs.
- **Billing alert.** Downloads leave R2 free of charge. Requests that miss the cache cost $0.36 per million, so a flood
  that evades the cache costs money.

Longer automatic bans need a paid plan. Pro allows two rules and blocks of up to one hour. Buy it when the
logs show a need. A ban list of our own would need a server in the read path.

Expect 5 to 10 GB with two full images, eight releases of deltas and the current packages. R2 charges
nothing for the first 10 GB and $0.015 to $0.0185 for each further gigabyte each month.

**A second copy** protects against losing the Cloudflare account or the bucket. The publisher uploads
the same objects and heads to a second provider with a separate credential, and the client has both addresses.

### Publication

1. Build and qualify the generation from a clean, merged revision.
2. Make the full pack and the delta packs. Apply each one and compare the digests.
3. Upload the objects with `If-None-Match: *`. Read each one back through the public address.
4. Sign the `candidate` head and replace it.
5. Update a test machine from the current `stable` release through the public address. It boots, confirms, and then installs one more test release **with the new
   release's own client**. A release with a broken updater stops here.
6. Sign the `stable` head and replace it. **This is the first step that users can see.**
7. Copy the release to the second provider.

The publisher stores each signed head as an object too. It refuses to publish a release that a supported older release can't
activate and confirm.

To withdraw a release, publish a head with a higher serial that names the older generation. The state format must allow it.

A weekly job deletes objects that no stored head of the last year names. It lists them first, and it stops when the series of stored heads has a gap.
Sources of published packages stay as long as those packages do.

### Installation

The installer keeps the image it installed, so the first update can already be a delta. It must compare that copy with the
medium's manifest and stop on a difference. Today it records the digest of whatever it copied. Public installer media are built from published
releases only.

### Monitoring

The outside watch in `stuff` checks every two minutes that the heads are reachable, validly signed and at least 14 days
from expiry, and that one random object has the right digest. A test machine performs a real update every
week. Either failure alerts the owner.

## What this removes

The Rust mirror server, its SQLite database, JWT and WebAuthn login, the Node frontend, the tunnel and the Oracle host.
`file://` repositories stay for development and tests.

## Alternatives considered

- **Content-defined chunks with a chunk index.** They match whole changed files in size, transfer more than twice as much as image deltas, and need a chunk store, an index and
  many range requests on the client.
- **Resolve packages on the installed machine.** It would need a solver, a filesystem writer and a second qualification
  path, because the machine would assemble a root that nobody tested.
- **Changed files by range requests.** This works from any base, with 5 to 214 ranges for each update. It transfers more than twice
  as much as image deltas and needs an index of local contents.
- **Deltas for every pair of releases.** Eight bases bound the cost. Older machines take the full pack.
- **Equal release keys in every image.** A thief who signs the highest possible serial would block the other key too, and a machine that missed the
  rotation would be stranded.
- **Keep the mirror server and repair its host.** Reads don't need any of its logic.
- **Host on the owner's machines, like the other registries.** One home connection would become a dependency of every update.

## Proof before it is called ready

1. Two consecutive releases install on an x86_64 virtual machine from an HTTP server, by delta and by full pack, starting from a fresh installation. The files have the published digests.
2. Power cuts during the download, the rebuild, the slot write and the first boot each leave a machine that boots and can update again.
3. The client refuses a changed byte in the head, recipe, frame and base, an older head, an expired head and an unknown key. A bad base falls back to the full pack.
4. A full state partition and a lost connection give a clear message and change nothing.
5. The client's peak memory stays below 256 MiB.
6. A publication interrupted at each step leaves the old release working.
7. A thief's head with the highest serial is accepted, and then a new epoch replaces the thief's key on the same machine. A machine three releases behind accepts the new key.
8. With the first provider blocked, and again with it serving an expired head, the client updates from the second.
9. A machine whose client is too old for the newest release reaches it through the intermediate release.
10. The owner's machine updates and rolls back on real hardware.

Activation supports x86_64 only. The format is the same for aarch64, and its updates wait for an
aarch64 activation path.

## Order of work

| Ticket | Outcome | Needs |
| --- | --- | --- |
| LAP-257 | Packs: make, apply and verify on real images | XSH zstd prefixes |
| LAP-258 | Signed heads, key epochs and a publisher that writes to a directory | LAP-257 |
| LAP-259 | `laputa-update`, proven in a virtual machine through gates 1 to 9 except the parts that need public hosting | LAP-258 |
| LAP-260 | The bucket, domain, rules, second copy and monitoring | Owner decisions |
| LAP-261 | Production keys and the first public release | LAP-259, LAP-260 |
| LAP-262 | The package catalog, `tar.zst` payloads and removal of the mirror server | LAP-258, LAP-260 |

## Decisions

- `LAP-256/hosting`: serve from an R2 bucket on the Free plan and retire the Oracle host.
- `LAP-256/copy`: the second copy is on GitHub, as release assets of this repository.
- `LAP-256/keys`: the owner holds the release key on their machine and both root keys offline. None of them enters CI.

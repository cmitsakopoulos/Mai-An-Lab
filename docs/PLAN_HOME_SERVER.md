# A home server that keeps your music safe (plan)

2026-12-28. H1 (safe to rely on) and H2 (join once) are built. Backups are left
to the user. It builds on what 5.0 made
([PLAN_5.0.md](archive/PLAN_5.0.md)): the server role, Mirror, Docker and the
Linux service all exist.

## What a household is

One person's devices. Copying music to somebody else, even at home, can count as
redistributing it, so a household is never several people.

All its devices share the same library: one database, one history, one set of
playlists and likes, the same Auto-Play. Only the files differ, because they cost
space: each device chooses what it keeps, and streams the rest from the others.
Other people are friends, and friends never get audio
([PLAN_FRIENDS.md](archive/PLAN_FRIENDS.md)).

## What was tried

A new server and a new Companion ran on one PC, with 24 to 60 made-up songs.
Not tried: two real computers, a real drive, Wi-Fi, or a large library.

| Tried | Result |
|---|---|
| From nothing to paired | Under 10 seconds, with the address and the PIN typed in |
| Every song copied to the server | Yes, byte for byte; 24 songs in 1.6 s |
| Server killed halfway | It went on by itself; the rest arrived within about a minute |
| A song's file lost on the server | Never came back until a restart. **Fixed**: it returns after the next scan |
| A song's file damaged on the server | Not noticed. **Fixed** (H1) |
| A song deleted on the laptop | The server keeps the file but lists it nowhere |

## What was missing

1. **Damage went unnoticed.** Each file has a checksum, but it was only worked
   out again when the size or date changed. **Fixed** (H1).
2. **A drive that was unplugged looked empty.** On Linux its folder stays. A
   scan then took every song as gone, and Mirror copied them all to the system
   disk. **Fixed** (H1).
3. **No check for space** before a song was fetched. **Fixed** (H1).
4. **Every device pairs with every other by hand.** A phone, a laptop, a desktop
   and a server is up to 6 PINs. **Fixed** (H2): 3, one for each device added.
5. **The laptop has to be open.** On a Linux desktop its Companion stops with
   its last page, and new songs wait for it.

## H1: safe to rely on (built)

- **A drive that is away keeps its songs.** The Companion remembers where the
  disk with each folder is mounted. When that disk has gone, or a mounted folder
  that had songs is completely empty, the folder is away: nothing is taken off
  the list, and nothing is written or deleted there. A folder of the computer's
  own disk that someone empties is still just emptied. A drive emptied on purpose
  also shows as away; taking its folder out of the library settles it.
- **The disk is never filled.** 1 GB stays free (a tenth of a small disk). Songs
  wait, Home says why, and they come by themselves once there is room.
  Songs sent by the phone and downloads are refused with the same reason.
- **Files are read again**, on servers only: about a thirtieth of them each night
  between 2 and 6, so each about once a month, after a scan that also finds lost
  files. One whose bytes changed while its size and time did not is damaged. Its
  checksum is taken back at once, so no phone counts it as a good copy and frees
  its own. The right bytes come from a device that holds them; the damaged file
  is kept for a month in the Companion's `set_aside` folder, in case a program
  changed it on purpose.

Tried with a real mount on one PC, with 24 songs: a disk too small stopped at 15
songs and got the rest once there was room; unmounted, all 24 stayed listed and
nothing was written in its place; two damaged files were found and had the right
bytes again within 15 s of the laptop coming back. Not tried: a real drive being
pulled out, a disk with real bad sectors, macOS, a large library.

## H2: join once (built)

**Pair a new device with one of yours, and the others let it in.**

- The new device makes a random key for each other computer. It writes only that
  key's SHA-256 in its own device record, which syncs like the rest of the
  library. The computer it is meant for then accepts that key as if it had paired
  the device itself. The key never passes through a third device.
- Two computers each do this for the other. If one is off, it happens once it is
  back.
- A forgotten device stays out: being forgotten wins over any older record.
- All devices must run this version. An older one is still paired by hand, and
  the Household page says so.
- A phone stays on one computer at a time. After pairing with a new one it
  briefly visits the others on the same network, so they hear of it.

**A server is found and set up from the phone.**

- **Find it nearby** (Hub → Devices & Sync) also works while the phone is
  connected, and lists a new server as such.
- A new server still asks for its PIN: being on the same network isn't enough.
  The installer prints it, `maian pin` shows it again, and `MAIAN_PIN` or `--pin`
  sets it.
- The phone then asks what the server keeps and where its music goes. It offers
  only the disks the server itself lists, with their free space, and warns when
  the library doesn't fit. This works only until the question is answered; later
  changes are made on the server's own page.

Tried on one PC, over its network address. Four real Companions took 3 PINs
instead of 6 and all met in under 10 s, also one that had been off; one that was
forgotten stayed out. The phone's real code, in a test, found a real new server,
paired and set it up, and the server and the laptop met about 11 s later. Not
tried: a real phone, two computers over Wi-Fi, from outside the home, Docker, or
the installer.

Not covered: the link from outside the home serves one phone per computer, so a
second phone that joined this way reaches the other computers at home only.

## Proposed order

| Step | What | Why then |
|---|---|---|
| H1 | **Safe to rely on** (built, above) | Before any real library goes on it |
| H2 | **Join once** (built, above): a new device pairs with one of yours and is known to all; a server is found and set up from the phone, without a terminal | What anyone new to the app meets first |

## Open question

Which machine will it be? The music goes on its own disk, not on a USB drive.

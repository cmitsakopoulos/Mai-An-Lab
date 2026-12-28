# A home server that keeps your music safe (plan)

2026-12-28. H1 is agreed and built. H3 and H4 are liked, not started. Backups
are left to the user, so there is no H2. It builds on what 5.0 made
([PLAN_5.0.md](archive/PLAN_5.0.md)): the server role, Mirror, Docker and the
Linux service all exist.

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
4. **Every device pairs with every other by hand.** Three people with a phone
   and a laptop each, plus a server, is up to 21 PINs.
5. **A household is one listener.** Plays carry a device, not a person, so one
   person's songs steer everybody's Auto-Play.
6. **The laptop has to be open.** On a Linux desktop its Companion stops with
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

## Proposed order

| Step | What | Why then |
|---|---|---|
| H1 | **Safe to rely on** (built, above) | Before any real library goes on it |
| H3 | **Join once**: a new device pairs with one member and is known to all; a server is found and set up from the phone, without a terminal | What other people meet first |
| H4 | **Who is listening**: each phone belongs to a person; plays, likes and Auto-Play are theirs, the music is everybody's | The largest change; it touches sync |

## Open questions

- **Q1. Which machine** will it be? The music goes on its own disk, not on a
  USB drive.
- **Q2. H4:** does everyone in the household share one history, or has each
  person their own?

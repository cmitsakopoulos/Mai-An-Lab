# A home server that keeps your music safe (plan)

Draft, 2026-12-28. Nothing here is agreed yet. It builds on what 5.0 made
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
| A song's file damaged on the server | Not noticed |
| A song deleted on the laptop | The server keeps the file but lists it nowhere |
| Backup of the library itself | Off on a new server, and nothing says so |

## What is missing

1. **Mirror is a copy, not a backup.** Deleted songs can't be found or put
   back, though their files are still on the server (`ignored_files` knows
   them). Their play history is gone.
2. **Damage goes unnoticed.** Each file has a checksum, but it is only worked
   out again when the size or date changes.
3. **A drive that is unplugged looks empty.** On Linux its folder stays. A scan
   then takes every song as gone, and Mirror copies them all to the system disk.
   (Read in the code, not tried.)
4. **No check for space** before a song is fetched. (Read in the code.)
5. **Every device pairs with every other by hand.** Three people with a phone
   and a laptop each, plus a server, is up to 21 PINs.
6. **A household is one listener.** Plays carry a device, not a person, so one
   person's songs steer everybody's Auto-Play.
7. **The laptop has to be open.** On a Linux desktop its Companion stops with
   its last page, and new songs wait for it.

## Proposed order

| Step | What | Why then |
|---|---|---|
| H1 | **Safe to rely on**: an empty drive is "away", never "all gone"; stop before the disk is full; re-check a few files each night and fetch a damaged one again | Before any real library goes on it |
| H2 | **A real backup**: Recently deleted on the server, with Put back; the library's own backup on from the start; one line on Home: "4,812 of 4,812 songs safe, checked last night" | The reason to have a server |
| H3 | **Join once**: a new device pairs with one member and is known to all; a server is found and set up from the phone, without a terminal | What other people meet first |
| H4 | **Who is listening**: each phone belongs to a person; plays, likes and Auto-Play are theirs, the music is everybody's | The largest change; it touches sync |

## Open questions

- **Q1. Which machine**, and does the music go on its own disk or a USB drive?
- **Q2. How long** does the server keep deleted songs?
- **Q3. Is H4 wanted**, or does everyone in the household share one history?
- **Q4. A second copy outside the house.** A server doesn't help after a fire or
  a theft.

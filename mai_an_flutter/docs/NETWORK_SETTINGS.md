# Network settings: critique and plan (5.3)

Settings → Devices & Sync on the phone (`lib/settings/sync_hub.dart`), and
forgetting a device, on the phone and the Companion. Built in stages, one
commit each. Rules: no feature is lost, the page stays on the settings kit
(`docs/SETTINGS_REDESIGN.md`), the accent colour leads, nothing animates
while nothing happens. No phone build is made for this alone.

## What is wrong

1. **A device could not be forgotten.** Remove on the Companion only ended a
   key, so the device stayed in every Hub. The phone could unpair only while
   connected, and forget only with two computers.
2. **The page answers the wrong question first.** It opens with a switch and a
   line of diagnosis. What people come for is: am I connected, to what, and is
   everything in sync?
3. **Adding a computer is in three places**: Find computer, More → QR, More →
   Manual IP. None of them says "add a computer", and "More" says nothing.
4. **The computer's own settings sit among the phone's.** Low power and the
   computer's page belong to that computer.
5. **Eight sections, two of them about the same thing.** "Stream songs" is
   under Sync this phone, the rest of streaming under Streaming.
6. **Rows that do nothing take room.** Transfers says "No transfers waiting"
   for good; Stay reachable shows its limits while it is off.
7. **The choice you made is the plain one.** In Mirror / Lower / Independent
   the two you did *not* pick are in the accent colour.
8. **Words**: "DSP acoustic offload", "Test Connection", "Manual IP".

## The page after

1. **Status card**: the computer in use, how it is reached, when the library
   last synced, and the switch. What waits to be downloaded is a row here, only
   while something waits.
2. **Devices**: every device, its own menu (use, always use, its page, low
   power, unpair, forget). The last row is **Add a computer**: scan its code,
   find it nearby, or type its address.
3. **Sync this phone** (the name the Companion uses too): Mirror, Mirror at lower res, Independent; the
   quality; Free up space.
4. **Streaming**: Stream songs first, then mobile data, then what is kept.
5. **When Mai An is closed**: Stay reachable; its limits only while it is on.
6. **Analysis on the computer** and **Report a problem** last.

## Stages

- [x] **N1 Forget a device**, everywhere at once (core, Companion, phone).
- [x] **N2 Status card and Add a computer.**
- [x] **N3 Sync this phone, Streaming**: sections, and the picked choice in
  the accent colour.
- [x] **N4 When closed, analysis, support**: words, folded limits.
- [x] **N5 Turned away.** The PIN is asked for once, not every two minutes,
  and never by a stranger's computer when the phone has its own. A computer
  that no longer knows the phone is dialled three times, not for ever; the
  phone says so once, marks it under Devices, and tries another computer.
- [ ] **On a real phone**: everything above. Nothing here was tried on one.

## Where things went

| Was | Is |
|---|---|
| More → Unpair device | the computer's menu under Devices |
| Computers: pin and bin buttons | the computer's menu under Devices |
| Test Connection, the computer's page, Low power | the menu of the computer in use |
| Find computer, More → QR, More → Manual IP | Devices → Add a computer |
| Transfers from the computer | a row under the status, while songs wait; **Sync now** asks again |
| Stream songs, under Sync this phone | Streaming, first |
| Stay reachable's timer and battery limit, always shown | shown while it is on |
| DSP acoustic offload → Offload to computer | Analysis on the computer → Analyse now |

Dropped: the hint "long-press a track and choose Send to your computer". That
menu row became Keep on the computer in 5.3.

## Next, by what the link journal of 14–23 December shows

All three are built and tested here, **not tried on devices**.

1. [x] **A computer that sleeps says goodbye.** The Companion closes the live
   link with `sleep` (Mac: `MaiAnPower`, now always on; Linux: logind through
   `gdbus`), `quit` or `phone-connection-off`. The phone shows "Asleep since
   14:32", stops the tunnel and looks every 2 minutes instead of every 4 to
   60 seconds. The computer's beacon, opening the app, a network change or
   asking for a song looks at once. With another paired computer that didn't
   say it sleeps, the search goes on as before. Best effort: a computer that
   loses its network first has still only "stopped answering".
2. [x] **Say what to do when only the relay is left.** After 10 seconds or
   more on the relay, the page says what is in the way and what gets past it.
   On a Wi-Fi that keeps devices apart, the Companion no longer suggests
   opening a router port: that can't help there.
3. [x] **A quieter journal.** A path is written down when it changes between
   direct and relayed, not at each new round trip.

## Direct links between different networks

They work without the same Wi-Fi, a cable or an opened port. In the journal of
14–23 December the phone, on mobile data, had a direct path to a public IPv4
address 24 times (about 35 to 95 ms).

- **Usual way:** the relay introduces the two, both send at once, and each
  router lets the answer in (hole punching).
- **An opened port** (UPnP, NAT-PMP, PCP, or forwarded by hand) makes it
  dependable, also when the phone's network is strict. The code is there; it
  has not met a real home router yet.
- **Can't work:** UDP blocked at either end; or strict NAT at both ends with
  no opened port and no IPv6. Behind carrier NAT a port opened on the home
  router doesn't help either.
- **Still to test:** a computer at home behind its own router with the phone
  on mobile data, and how fast a song comes over such a path.

## Notes

- **Forget** is for every device of the household, **Unpair** is this phone
  and one computer. Both say what stays.
- Forgetting works with nothing connected: the phone writes it down and the
  others hear at the next sync. A computer paired again after it was
  forgotten is taken back (`KnownComputer.paired`).
- Unpairing tells the computer when it is connected (`POST /api/v1/unpair`).
  Its only computer then forgets the phone, so no ghost stays in the Hub.
  Otherwise the phone moves to the next computer it is paired with.

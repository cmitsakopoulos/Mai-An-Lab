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

1. **A computer that sleeps says goodbye.** The phone only hears that it
   "stopped answering", and can't tell sleep from a lost network, so it keeps
   searching. The Mac already sees its own sleep (`power_watch.dart`, used for
   Soulseek only) and Linux can (logind's PrepareForSleep). How many of the 97
   drops were sleep is not known: 92 were with the Mac, whose own journal was
   not read.
2. **Say what to do on a Wi-Fi that keeps devices apart.** 640 of 787 path
   readings were relayed, and songs came over the relay at 0.4 to 1 Mbit/s,
   under what a FLAC needs. Nothing free makes the relay faster; the cable or
   the phone's hotspot does. The status card can say so where it happens.
3. **A quieter journal.** 798 of 5774 entries are only a new round trip on
   the same path.

## Notes

- **Forget** is for every device of the household, **Unpair** is this phone
  and one computer. Both say what stays.
- Forgetting works with nothing connected: the phone writes it down and the
  others hear at the next sync. A computer paired again after it was
  forgotten is taken back (`KnownComputer.paired`).
- Unpairing tells the computer when it is connected (`POST /api/v1/unpair`).
  Its only computer then forgets the phone, so no ghost stays in the Hub.
  Otherwise the phone moves to the next computer it is paired with.

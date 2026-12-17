# Private iPhone parity review, 16 December 2026

The comparison uses the [5.2.1 release notes](../CHANGELOG.md), Android and
shared code on `7bf29aa`, and the private build 38 source at `7207c960`.
Build 38 already includes master through `dab3d5e`. The Android tree is
identical at those tips. The only later upstream implementation at review
time was `search/5.2` at `0f055a6`. Its five Flutter implementation and test
files brought the anchored menus. The renamed plans and the proposed 5.2.2
combined capsule, separate Downloads page and 50-entry shared history
describe future work.

The previous parity branch at `cb31f06` was left intact. Its player controller,
playlist actions, Companion engine and iPhone display name match build 38.
Build 38 also has the Bonjour browser and discovery logic from the earlier
`9f0346d` parity work. The private line keeps the newer import recovery,
session journal, VPN rechecks, file descriptor handling, saved album queue,
lock preference and paired playback fixes. No upstream branches were changed.

## What the iPhone can do

| Area | Delivered behavior and boundaries |
| --- | --- |
| Search | Use the source menu, sort by the selected source's fields, refine results, switch folders and tracks, select items and choose a peer. The iPhone uses its selected session, with setup available by choosing Soulseek again. The results summary announces state changes. A stale result or changed session now explains why a download cannot start. |
| Downloads | The Search toolbar opens the existing Downloads sheet even while idle. It counts waiting, running, paused, failed, stopped and finished work. Status, Retry, Cancel, Dismiss and Close remain usable at large text sizes. The album controls retain a single active peer. |
| Library | Files folders, import recovery, playlists, grey tracks, sync and playback stay on the private implementation. The anchored sort menu includes per-view controls. Track extents follow text size. Library and Search have larger targets, named controls and selected states. |
| Playback and sync | Private iPhone code keeps the compact dock, paired output through track changes, system controls, playlist Undo, scoped file access, Bonjour discovery, pairing and library sync. Conversion uses the iPhone's supported local formats. The Soulseek path preserves the original when a requested conversion is unavailable. |
| Providers | Local results remain available. Direct Qobuz and Deezer account search, preview and downloads require VPN and DNS verification that this iPhone build cannot provide. Supported computer destinations remain available for eligible jobs. Moving a job locally checks the route before cancelling the computer's copy. |
| Private sessions | Direct uses the saved iPhone account. Via Mac Companion uses its paired session. The private accounts are separate from household login distribution and remote job handover. Through-Mac searches alone do not establish a community session. |
| Platform | Android app installation, USB accessory transport, the Android foreground service and Firebase wake are platform-specific. iOS background work is limited by granted execution time and the selected leave policy. Direct continuation over VPN requires verification. |

## Try someone else

Build 38 offered the Downloads action even when its in-memory list was empty.
It could cancel the old request before saving a replacement, discard a partial
and put the alternate at the back of an album. The Search result picker is a
separate, explicit choice of peer.

The iPhone action uses the transfer's own group. Without an eligible peer
it performs one visible lookup for the track on the current session. It
leaves the Search tab untouched. It skips attempted, duplicate and queued
peers and rechecks the active transfer before acting. A receipt lacking
quality metadata requires an exact filename and byte count for a new lookup.
Peer metadata can never establish byte identity between different recordings.

Direct saves the change in the original slot before releasing the old socket.
It uses a separate receipt for the new peer and keeps the original available
through a failed switch. A refusal, interruption or **Return to original**
restores a previously active request paused. Tap **Resume** to continue.
Pending tracks behind the active track do not offer a source switch.
Via Mac cannot resume arbitrary partial bytes, so an active partial remains
in place and the row explains the limitation.

## Browse from a conversation

On an online Direct or public Via Mac Companion session with community support,
open **Soulseek → Community → Messages**, open a conversation and tap the folder
button **Browse files**. The person button **About [username] → Browse files**
still works. In build 38 only the person button was present in the conversation.
Another route is **Community → Browse a user → OK → Browse files**. A private
test session does not offer public community features.

The first folder now starts below the measured header. Tap the folder name
to see its files. The download button is a separate action. Back returns to
the conversation and retains an unsent draft. The user sheet disables browse
for a known offline peer. A browse error is shown separately from an empty
playable share.

## Queue and scroll follow-up

Fetched master again at `7bf29aa`. Its Android directory is identical to
the iPhone baseline `9d4b524`, which already contains that master. The shared
upstream sheet counts pending work as active. The iPhone baseline kept that
grouping even when its row said “Waiting to start”.

Downloads now counts pending jobs, peer requests, remote queues and handover
waits as queued. Only a started local job or a reported transfer counts as
downloading. Local jobs include preparation and filing. The worker and resume
journal still use their original states and exact offsets. A paused partial
shows the amount received, with a total only when known. A zero-byte pause
says the download has yet to start. Via Mac still restarts interrupted files.

The full dock is measured in `app_shell.dart`. Library tracks and expanded
albums already reserve its height plus 16 logical pixels. Search also has
a floating back-to-top button outside that dock. Long lists now reserve an
extra tap target while that button is visible. The simulator fixture scrolls
30 tracks to the end at 100% and 200% text with the session and player shown.
It opens and cancels the final file confirmation in both themes and checks
that tapping the last track in each Library view changes the playing track.
Local Search matches wrap the count and Show control at large text sizes.
The 320-point widget check taps Show and See all in Library at 200% text.
The recovery capture switches away from a scripted 4,194,321-byte partial,
then checks that returning restores that exact offset with Resume available.

## Qobuz and Deezer review

Android's `DownloadVpn.kt` checks the selected network, routes and DNS, binds
download connections and closes them on loss. The iPhone's Soulseek Direct
guard covers its own protocol sockets. It supplies no equivalent lease to
provider HTTP clients. In `mai_an_flutter/lib`, `main.dart` blocks the account
search client, `search/preview_player.dart` blocks direct previews and
`downloads/download_vpn.dart` rejects local provider acquisition on iOS.
The phone's inbound `sync/search_rpc.dart` has no Android network facts there
and fails closed for account requests. Stored settings, local catalogue hits
and the separate public New Releases lookup are distinct from account search.

For an eligible existing result, a capable protected computer can take an
addressed job. The iPhone checks eligibility before cancelling any waiting
computer job. The computer's `provider_download_runner.dart` uses
`HostVpnGuard.createBoundClient`. There is no ready phone-to-computer
account search route. The Companion's `mac_online_search_rpc.dart` serves
its own page. Its VPN verdict can be cached for eight seconds and some media
fetches use ordinary HTTP clients. Simply forwarding the page calls would
leave a gap when routes change.

A safe next step is a capability negotiated over the authenticated paired
link. Require the computer's role and login checks, hold the same monitored
VPN and DNS lease as the download runner for every provider request including
redirects, previews and covers, and abort on route or link loss. Return
bounded media bytes and result identifiers, keep credentials and signed URLs
off that interface, and submit downloads through the existing addressed
queue. Exercise unknown, split and lost routes, stale results, pairing loss
and old Companions using fixtures before enabling it. Keep the iPhone's local
block in place. This review enables no new network path.

## Verification

- `mai_an_flutter/test/iphone_parity_test.dart` exercises menu geometry, keyboard,
  semantics, reduced motion and transparency, contrast themes, touch targets
  and Download actions with enlarged text.
- `mai_an_flutter/test/iphone_peer_actions_test.dart` uses controlled engine
  events for switching, missing and stale candidates, restored receipts, both
  community routes, both chat buttons, drafts and error states.
- `soulseek_ios/tests/RunnerTests` drives the native queue against temporary
  journals and scripted transfers, including a failed write, a relaunch with
  a partial, alternate denial, interruption, undo and byte-isolated completion.
  `JournalTests` checks actual resume offsets and publication.
- `soulseek_ios/tests/CommunityTests` and the paired community fixture run
  against independent loopback peers. The latter exercises the public-route
  adapter in isolation, including a verified download.
- From `mai_an_flutter`, run `python3 tool/iphone_parity_capture.py UDID OUTPUT`
  on a booted test simulator with the iOS dependencies prepared. The fixture
  uses the real app shell, a temporary catalogue, synthetic peers and held
  downloads. Its explicit login does not test automatic connection.

The simulator and host checks do not establish physical iPhone acceptance.
Verify the integrated build on the phone for real VoiceOver and display
settings, repeat searches, carrier and VPN changes, background limits,
screen lock, account takeover, Files access, audio routes and actual peers.

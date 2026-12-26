# 5.3 Mac Companion launcher

Two builds may share a version. When opening the app, the launcher checks
for a single listener on the UI port and checks whether that process maps
the bundled executable. A match reopens the page unless the login item
requested a silent launch. A different or uncertain match leaves the
running process alone. Quit the other copy normally when idle to switch.

A cold launch requires both an empty listener result and a failed loopback
connection. These checks are separate snapshots. A process can change
between them. The installer and its explicit restart path are unchanged.

Run the launcher test from the Companion package. It extracts the entry
point and substitutes commands for listener discovery, HTTP, UI and startup.
A signed bundle swap and actual login-item startup still need Mac testing.

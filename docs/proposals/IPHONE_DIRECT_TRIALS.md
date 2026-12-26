# iPhone Direct search and session checks

The older simulator trials exercised a running app with synthetic peers. This is the reusable part of those trials for a current test port. The old runners assumed specific app storage, session controls and an older Search toolbar. Keep them out of routine device tests.

Use a disposable app database, fake account storage and a local fixture with no external access. The peer roles correspond to the existing [SearchPressure fixtures](../../soulseek_ios/tests/SearchPressure/). The examples below are expectations, not test results. No live account or saved session is needed.

## Start with a quiet connection

Start offline with Direct selected. Submit a query shared by one group of peers, then submit three different queries answered by disjoint groups. One successful login should cover all four. A late result from a stopped search must not enter the next one. Moving the keyboard focus or switching sources must not replay a request.

## Separate an incomplete search from an empty one

| Fixture | What to check |
|---|---|
| Keep a slow album transfer active, then fill the local peer allowance with search replies | A separate Browse still answers. Album progress continues without a manual retry. The crowded search is marked incomplete. |
| Let the backlog clear and activate Retry in the search results | The Retry control is reachable below the query. A new request answers without stale peers from the old request. |
| Ask for an unshared title on a healthy fixture | The result is empty. It must not claim the route failed. |
| Make the selected route unavailable | One failed attempt and a visible explanation. No loop in the background. |
| Simulate a second login taking over | Another query cannot reclaim the session. Require a deliberate action in the account controls. |

## Exercise the user controls

Use two synthetic folders with four lossless tracks and one lossy track. Select the source, sort by size, filter to lossless, then switch between folders and tracks. Check that the four remaining tracks can be selected and that Cancel clears the selection. Inject one failed transfer. Retry should create one waiting item, and Cancel should remove that item without disturbing the album transfer. Repeat on a short screen with enlarged type.

## Check what survives a relaunch

Background the fixture, then reload the same scratch database. Check the order and causes of the session events across the restart. Check the search-stage counts against the fixture. Counters must be nonnegative and bounded. No query, file path, peer name, account field or address should appear in the diagnostic summary.

Which checks belong in the fast fake-platform tests, and which still need a simulator with the native Direct engine? In particular, the cooldown and background behavior should follow the current session policy before these cases become assertions.

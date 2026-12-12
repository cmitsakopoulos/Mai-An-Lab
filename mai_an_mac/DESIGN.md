# Companion design notes

The rules the Companion's pages follow. New pages follow them, and reviews
check them. Styles live in `src/ui_style.dart`, page markup in
`src/ui_page.dart`, and the page scripts in `src/ui/`.

## Page anatomy

Every page is built the same way, top to bottom:

1. **Title row** (`.page-head`): the title, one line on what the page is
   for, and at most one primary action on the right (`button.primary`).
   Secondary actions go in a ⋯ menu (`more()`), not beside the primary one.
2. **Toolbar** (`.lib-bar.toolbar`), only when the page has search or
   filters. It sticks to the top while the page scrolls, and gets a hairline
   once it is stuck.
3. **Sections** (`.sec` with `.sec-head`): a title, one short line of
   description, and right-side actions. Give a section `id="sec-<name>"` and
   it can be linked: `#devices/updates` opens Devices at `#sec-updates`.
   Inside a section, `.sub-head` names a group of cards. Don't nest
   sections, and don't use the old upper-case `.section-title`.

In scripts: `secHead(title, desc, ...actions)` and
`stateBox(kind, title, text, action)` from `core.js`.

## Empty, loading, offline, error

One component, `stateBox`, with four kinds:

| Kind | When | Says |
|---|---|---|
| `empty` | Nothing to show yet | what will appear here, and how to get it |
| `loading` | Waiting on the phone or the disk | what it is fetching |
| `offline` | Needs the phone, which isn't live | what connecting would show, or that the phone needs an update |
| `error` | It failed | the error in plain words, plus **Try again** |

Never leave a blank card, and never show a spinner without words.

## Spacing and type

Spacing steps: 4, 8, 12, 16, 24, 32 px. Within a card: 12–16. Between
cards in a grid: 16. Between sections: 32 (24 right under the title row).

| Text | Size / weight |
|---|---|
| Page title (`h1`) | 26 / 700 |
| Section title (`.sec-head h2`) | 17 / 650 |
| Card title (`.card h2`) | 15 / 650 |
| Body | 14 (13.5 in dense lists) |
| Secondary (`.small`, `.mute`) | 12.5 |
| Captions, badges (`.tiny`, `.badge`) | 11–11.5 |

Numbers that change (counts, times, sizes) use `.num` (tabular figures).

## Cards

- A card holds one thing: a device, a chart, a list. When two cards always
  appear together, merge them.
- A card's header (`.head`) is title, optional `.sub`, and right-side
  actions. Icon squares (`.ico`) are for cards that report status, not
  decoration.
- Outlines are solid hairlines (`--line`); no glows.

## Sheets, modals, messages, menus

| Use | For |
|---|---|
| ⋯ menu (`openMenu`, `more`) | Secondary actions on a row or card |
| Sheet (`openSheet`) | Editing or reading something bigger than a row, while the page stays in view: tag editor, config.toml, a song's details |
| Modal (`confirmPrompt`, `confirmAction`) | Only to confirm something destructive or costly. The phone's own wording comes first (`confirmAction`). Never `window.confirm()` |
| Message (`notify`) | The result of an action the person just took, as a notification on this computer, never in the page. `kind: 'problem'` for what didn't work. A form mistake goes under its field (`fieldError`) instead. What the server notices by itself (a song that couldn't be got, a phone gone) it notifies itself; the page doesn't repeat it. Never the only place an ongoing problem is reported: that goes on Devices → Worth a look. A server, and the page opened from another device, post none |

## Navigation

The sidebar is grouped by what you do: **Listen** (Home, Library, Search,
Playlists, Jarvis), **Shape** (Sound, Metadata, Listening),
**Devices** (Devices, Transfers). Settings is pinned at the bottom.

- Number keys follow the sidebar order: 1 to 0, then `,` for Settings.
  `g` plus a letter jumps too (`g d` Devices, `g u` Updates).
- Old addresses keep working through aliases (`#phone`, `#updates`,
  `#reports`, `#overview`).
- A sidebar count is a number for things waiting, `!` (red) for a problem,
  and `●` (accent) for something ready.
- Pages take a second part where it helps another page link in:
  `#playlists/<id>` selects a playlist, `#library/recent` (Tracks, last played
  first) and `#library/top` open there, `#settings/<key>` lands on a row.

## Home

Home is for listening, not for status. Order: now playing (art, controls,
the next four tracks), what's moving right now (only when something is),
new releases from your artists, your playlists, recently added albums,
recently played tracks, and the week's listening. Device status is the one
line under the greeting, with a red "N things to look at" link to Devices
when there is something; Home never shows warnings itself. Shelves are
horizontal rows of 148 px tiles with a play button over the cover on hover;
a shelf with nothing in it is hidden, not shown empty. Before any phone has
paired, the pairing card is the first thing on the page.

## Listening

Built from the Mac's copy of the phone's plays (`GET /api/library/stats`),
so it works while the phone is away. A range switch (7, 30, 90 days, all
time) sits where a page's primary action goes. Order: four summary tiles
(time, played through, played-through share, different tracks; time and
listens compare with the period before), time listened per day, week or
month, most played (artists, albums, tracks, genres; a click filters the
Library, double-click on a track plays), when you listen (hour, weekday),
and the library's make-up. Charts are one series in the accent colour:
bars with rounded tops, a hairline baseline, the largest value as the only
axis label, and a tooltip on hover or focus (`.chart-tip`).

## Settings

One page for both devices. The phone's rows come from `settings.manifest`;
each field's `group` puts it in the rail, and cards inside a group are named
for what they hold (Qobuz, Library tabs), with a device badge on the card.
This Mac's own cards live in `#setMacBlocks` (`ui_page.dart`) with
`data-group`, `data-device` and `data-keywords`, and are moved into place.
Link to a setting with `go('settings/<key>')` or a group with
`go('settings/<group>')`; the row is unfolded, scrolled to and flashed.

## Covers

Album art comes from `/js/covers.js`. `coverArt(path, {seed, size})` draws a
placeholder at once (a gradient and the album's first letter, stable per
album) and lays the cover over it when the Mac has one; `mosaic(tracks,
{color})` is a playlist's cover, like the phone's (four albums in a 2×2 grid,
one if fewer than four have art, the playlist's colour if none). Tiles ask
only once they scroll near view, batched into `POST /api/covers`; the Mac
answers from `covers.json` and asks the phone (`art.covers`) for the rest.
Covers show while the phone is away once they've been fetched. Never put a
bare `<img>` of `/api/now/art` in a new page: use these, so missing art looks
the same everywhere.

## Safety

Everything from the phone (names, titles, tags, file names) goes in with
`textContent` (`el()` does this), never as HTML. A drawing error in one part
of the page is caught, logged and notified as a problem; it must not stop the
rest of the page.

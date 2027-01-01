# Changelog

Every release of Mai An: the Android app, the Mac Companion and the Soulseek
engine, which ship together under one version. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/). How releases are made is in
[docs/RELEASING.md](docs/RELEASING.md).

## [Unreleased]

Friends (5.3): households that know each other, without audio ever leaving
the household. Plan: docs/archive/PLAN_FRIENDS.md.

### Added

- **Devices & Sync polish, real internal mirrors, and interactive drive tools.**
  Settings → Devices & Sync no longer redraws the whole page on every refresh;
  section titles (`Devices` + ⓘ, etc.) are larger and use your devices' real
  household names instead of "This device" or "Phone". Legacy hidden "Small
  copies" are removed from the UI and automatically migrated into real Opus 192
  mirror files on the internal disk; songs sitting on a mirror drive that aren't
  on its source drive are revealed as **Mirror exceptions** in Library health,
  `Tools → Diagnostics`, and `Check this drive`. Drive tools (`Check this drive`
  and `Clean up`) now open and close cleanly as native fold rows with matching
  styling and animation, no card overflow, and let you select individual songs
  to move/copy to the mirrored drive, search for lossless replacements on
  Soulseek, open in Library, repair, or delete. Phone-specific **Streaming**
  (condensed from `Remote / Server`, without the vertical accent bar) and
  **Stay reachable** controls now live inside each Phone device's expandable
  menu under **Devices**, keeping drives independent from device controls.
- **Unified Companion Hub (Devices & Sync merged into Hub).** On the Companion,
  the separate `Settings → Devices & Sync` tab is removed and merged straight
  into **Hub** (with legacy `#settings/sync`, `#settings/add`, and
  `#settings/companion.*` deep-links redirecting automatically). Each device's
  active Hub card now combines live vitals/tabs with its device controls
  (`Streaming`, `Stay reachable`, `Icon`, unified `Companion`/`Server` role
  toggle, and multi-drive summary instead of stale single-disk readouts).
- **The Companion's Hub is a Map or your Devices.** A switch at the top goes
  between the household's map, with the selected device in short, and one device
  at a time with its facts, drives and settings. Neither is a long page any more.
  The sync, whatever needs a look and **Add a device** share one line on top.
  Settings that do nothing now aren't shown: Stay reachable's limits only while it
  is on, one drive open at a time.
- **Regions on the map** (Companion, off until you turn them on). Each device can
  show the region its internet address is in. The table of addresses, by
  [DB-IP](https://db-ip.com), is downloaded once (about 60 MB) and read on the
  computer: your devices' addresses are never sent anywhere. With a VPN on, a
  device shows where the VPN is.
- **Post-quantum mTLS and automatic public Wi-Fi stealth.** The remote and friend
  links now negotiate hybrid post-quantum key exchange (`X25519MLKEM768`) whenever
  both devices support it. On unrecognized/public Wi-Fi or captive portals, paired
  devices stay silent (no LAN discovery beacons, no plaintext token probes, no
  exposed LAN port) and stay on the encrypted tunnel; on your trusted private
  Wi-Fi, they automatically use the fast local link.
- **Hub network & Sync pills.** The Hub's sync bar now shows your current network
  and encryption state on the left (`Private Wi-Fi`, `Public Wi-Fi · Direct`,
  `Mobile · Direct`, `USB cable`) beside a compact `Sync` pill at the same height.
  Tap the network pill to inspect the connection or switch whether a Wi-Fi is
  treated as private or encrypted.
- **Play your library in other music apps** (Companion, off by default). Settings →
  This computer → Music apps lets any app that knows Subsonic, on an iPhone,
  Android, Windows or Linux, browse, search and play what the Companion holds,
  with covers, synced lyrics and similar songs from Mai An's own analysis. What
  you hear there counts as a play. Each app gets a password of its own that you
  can remove. Home network or your own VPN only; the apps can't change anything.
- **Soulseek search looks like music**. Results show their album's cover, taken
  from your library or looked up on Deezer while "Fill in missing details" is
  on. `1975 - Album [FLAC 24-96]` reads as the album, its artist and its year;
  the name it is shared under is in its details. Songs in an open album have
  their number. Rows wait, arrive and change places smoothly, unless your
  system asks for less motion.
- **A common Soulseek search no longer freezes the page** (Companion). It was
  sent every file of every answer, close to 30 MB at a time; now only what it
  shows.
- **See which devices share a setting.** Their icons stand beside its title; a
  device that has something else has its icon at the corner, and a tap shows
  where it stands. After a change, "This device" keeps it there and "Household"
  gives it to all. Shared are the accent color, Library sort, default quality and
  default format, and between phones also the color style, the Library's and the
  Search page's sections, and Jarvis.
- **An icon for each device.** Pick one in Devices & Sync; every device shows it.
- **Selectors you can slide.** Drag the pill along and let go on your choice, or
  tap as before. Every selector, on the phone and the Companion, now has the
  tab bar's rounded look.
- **Clearer names in Devices & Sync.** "This device" holds which songs are on it
  and in which quality; "Remote / Server" holds how the rest streams.
- **The Companion's settings look like the phone's.** The same pages in the same
  order, names over cards with their explanation behind an ⓘ, switches in the
  accent color, and short choices that slide. Rows use the phone's own words.
- **"Download here".** One short name for getting a song onto the device in your
  hand, on the phone and on the Companion.
- **Softer menus.** The quick buttons of a held song stand in one rounded bar, and
  the Companion's dropdowns open the app's own menu, not the desktop's.
- **One card to choose a quality.** Pick a file type, Original, Opus, AAC or MP3,
  and then a bitrate; the size follows as you tap, and Original says what the file
  is, such as "FLAC 16/44.1 · 950 kbps · 24.4 MB". It is the same card for one
  download (hold a song that streams, then the dropdown on "Download to this
  phone"), for everything a device keeps, and for streaming, with one choice for
  Wi-Fi and one for mobile data.
- **One default format for the household**, set on the Companion: Settings →
  Soulseek → Downloads. It is Opus 192 until you choose, reaches every device at its
  next sync, and is marked on every card.
- **MP3 as a smaller copy**, at 192, 256 or 320 kbps.
- **Each drive decides what it holds.** Devices & Sync has a card for every drive
  of a computer and for the phone, the same on both, with how full it is and what
  it mostly holds. Each is *Independent*, with the songs you put there, or a
  *Mirror* of the whole library, of another drive or of another device, in the
  quality you want. A mirror shows what it will take and starts when you say so;
  it only adds. The phone can change the computer's drives, and the Companion
  the connected phone's.
- **Immutable** keeps a drive's quality as it is, whatever you choose elsewhere:
  nothing on it is converted, and nothing comes in another quality. A drive of
  FLAC stays FLAC.
- **Check a drive** for damaged and missing files, doubles and songs with no
  lossless file, and repair or get again what another device still has.
- **Copies are normal music files**, with tags and covers, in your music folder.
  A copy goes only when you delete its song from the library; files Mai An didn't
  make are never touched.
- **Copy once.** Put a drive, a playlist or the whole library on another drive, in
  any quality. It says how many songs, how large and how much room there is
  first, and goes on after a restart.
- **Keep a playlist on a device.** A playlist's menu has "Keep on…", which also
  brings the songs you add to it later, and "Copy once to…".
- **Clean up a drive.** It looks for songs another device or connected drive holds
  too, shows what it found, and deletes only once you agree, never the last
  lossless file. On the phone it replaces Free up space.
- **Removing a song says if it will come back**, when a drive or playlist you keep
  there asks for it.
- **Fewer settings for streaming and quality.** What a choice brings stands under
  it: on Wi-Fi only there is one quality, and mobile data has its own once songs
  stream there. "Automatic" and the switch to play the original when connected
  are gone; the quality button in the player has "Play it from" for that.
- **The quality you choose is the most that is sent or kept**, whatever the file
  type. An MP3 or AAC above it is made smaller too; one at or below it goes as it
  is.
- **Pin what you use to the menu** (Companion). Metadata, Sound, Updates and
  Diagnostics each have a "Pin to menu" button. Right-click a pin to take it out.
- **Search is not empty before you search** (Companion): your last searches, new
  releases from your artists, and your top artists and songs of the last 30
  days. It shows the parts your phone's Search page shows.
- **The Companion has its own window on Linux.** The app icon opens Mai An in a
  window of its own, without a browser around it, which remembers its size. It
  uses GNOME's own web view (gjs and WebKitGTK); without those the page opens
  in the browser as before.
- **Your Companion reaches your server from anywhere.** Away from home it goes on
  syncing and streaming over an encrypted link, as the phone does, and goes
  straight to the server again when it is back. Nothing to set up: a computer
  that was never on the server's network only has to be paired with your phone,
  which introduces them. Both computers need this version.
  *(Untested between two networks.)*
- **Accent colour, library sort and default quality are the same on all your
  devices.** Choose them on the phone or on the Companion, and the others follow
  at their next sync. A new phone takes what you had. Everything else in Settings
  belongs to the device it is on.
- **One line says how the sync stands** (Companion), on the Hub and at the top of
  Devices & Sync: everything is in sync, what is on its way, or what waits for
  which device, with Sync now beside it.
- **Choose what Soulseek shares** (Companion): Settings → Soulseek, as on the
  phone. The folder was fixed and shown nowhere, and an
  empty one stops downloads on this computer.
- **Search has its own page** (Companion), laid out like the phone's: one box,
  Folders or Tracks, one Filters button and one Soulseek button that holds
  everything about the connection. Home's box searches your library and offers
  to search Soulseek. A search goes on while you are on another page, and its
  results are there when you come back. Results that arrived last were lost,
  which could show "Nobody shared anything" after 250 people had answered.
- **The whole folder** (Companion). Opening a folder in Search lists every song
  in it, not only those that matched your words, and **Get album** downloads
  them all.
- **What Soulseek shares is remembered** (Companion) over a restart, with each
  song's length and quality for the people who find it. A folder whose drive is
  not connected says so.
- **Library health** (Companion): whether every device is up to date, the
  database is sound and backed up, and what needs a look.
- **Hold and swipe to pick many songs** (phone). Hold a song and keep moving up
  or down: every song you pass is ticked, and moving back lets go of it. At the
  edge the list goes on by itself. Held and let go, a song still opens its menu.
  Works in Songs, Albums, Artists, Genres and your playlists. The bar has
  **Select all**, names its buttons, and says how much space the songs you are
  about to download take, in the quality your phone keeps.
  *(Untested on devices.)*
- **See every song on its way to your phone.** A song you download shows a ring
  that fills, then a tick. Tap the ring to cancel. Hold the Tracks icon, or
  tap it again while you are on Tracks, to list **All**, **On this phone** or
  **Not on this phone**; the icon shows which. The last one has a download button
  on each song and one to
  download everything, or just what you searched for, and says how much space it
  takes. The Downloads page lists what is coming **Between your devices**: each
  cover fills with colour as its song arrives. The capsule over the mini player
  counts them, the computer's card in Devices & Sync has one line with the time
  left, and the notification opens Downloads. The history keeps one line for
  the whole batch.
  *(Untested on devices.)*
- **A new phone fills up in two taps.** Pair with your computer and its library
  appears, with one button: **Download your library**. The first download asks
  once how large the files may be and shows what your songs would take each way.
  Albums and playlists have a download button too, and the first set-up can pair
  by QR code. *(Untested on devices.)*
- **Pair once** (phone and Companion). Pair a new device with one of your
  devices and the others let it in by themselves; one that is off follows when
  it is back. Every device needs this version. A device you forget stays out.
  *(Untested on devices.)*
- **Set up a home server from the phone.** Hub → Devices & Sync → Find it nearby
  lists a new server, also while the phone is connected to another computer.
  Type its PIN, then choose what it keeps and which disk its music goes on. The
  phone says when your library doesn't fit there.
  *(Untested on devices.)*
- **`maian pin`** shows a server's PIN, and `MAIAN_PIN` sets it (Docker). The
  installer ends with the PIN and the steps on the phone.
- **Missing details can fill themselves in** (phone and Companion). Off until
  you agree: Home asks once, on the computer, or on the phone if there is no
  computer. Songs without a year, genre, track number, ISRC or MusicBrainz ID
  are looked up on MusicBrainz, Deezer and iTunes, and a gap is filled only
  when independent sources agree. What a song already says is never changed or
  questioned. After the first 20 songs it stops and shows what it found, and
  goes on when you say so. What was found stays in the library, on all your
  devices, and is never written into a music file; your own edits still are.
  Tools → Metadata and Settings → Metadata show it all, with Undo and Undo
  all; what you undo stays empty. One computer does it for all your devices,
  or the phone itself without one (while the app is open, not on mobile data).
  Song and artist names go to those services. A genre is filled in only when
  the shop's and MusicBrainz's agree. Switching it off stops it at once.
  While it works you can see it: Home shows how the first 20 are coming along,
  and Tools → Metadata and Settings → Metadata show a progress bar, the song
  just checked and what was found.
  *(Untested on devices.)*
- **Settings → Metadata is one page now** (phone). On top you see each song as
  it is looked up, and which services know it. Below is what was found, with
  Undo. Then comes "Needs a look": songs that only one service knows, or that
  the services disagree on, each with what they say. Tap a value to use it, or
  leave it blank; nothing there is used by itself. Songs looked up before this
  are looked up once more if something is still missing.
  *(Untested on devices.)*
- **What was found is folded away** (phone and Companion): pictures, artists and
  songs are each one closed line with a count. Open one to see what is in it and
  undo a single thing, an artist's songs, or all of that kind at once.
  *(Untested on devices.)*
- **Sync now** (phone and Companion). A button on the Hub, or a swipe down on
  the phone, reaches every device at once: the other computers sync, a sleeping
  phone is woken, and you are told what was sent and received, or who could not
  be reached.
  *(Untested on devices.)*
- **The Hub shows which way data goes** (phone and Companion). Arrows run along
  a link in the direction of what moves, one lane each way; a single light going
  back and forth means two devices are comparing. Each device says what it does
  ("Getting 3 changes"), and a sign beside each link says how it is connected:
  cable, Wi-Fi, same network, internet or relay. Links are muted at rest and
  change hue only while something moves, so an idle Hub no longer animates.
  *(Untested on devices.)*
- **"Find one online" is faster** (phone and Companion). Pictures show as each
  service answers instead of after the slowest one.
  *(Untested on devices.)*
- **Edit anything where you see it** (phone and Companion). Hold a song, album,
  artist or playlist, or right-click it on the Companion, and choose Edit.
  A song: title, artists, guests, album, cover, year, genre and track number.
  An album: name, artist, year and cover, for all its songs. An artist: name,
  picture, genres and country. A playlist: name, colour and cover. Pictures
  are found online or are your own. On iPhone, **Pick a photo** opens Photos
  and shares just the one you select with Mai An. Save keeps a square copy
  in the library. The Companion also edits several selected
  songs together. Your edits always win over what was looked up and reach all
  your devices. What you type goes into your music files too; pictures you
  choose stay in the library. This replaces the artist editor and the
  Companion's tag editor.
  *(Untested on devices.)*
- **Artists' genres and countries come with it** (phone and Companion). They
  are found through a matched song, not the name alone, kept once in the
  library for all your devices, listed with Undo, and used by Auto-Play. What
  you set yourself always stays. What the phone knew of artists moves into the
  library on first start; matches that were never confirmed are left behind.
  *(Untested on devices.)*
- **Songs by several artists belong to each of them** (phone and Companion).
  "Migos & Pop Smoke" is now two artists, each with their own page, picture,
  genres and country, and guests in a title such as "(feat. Not3s)" count too.
  A band that is really called "Emerson, Lake & Palmer" stays one. If a name is
  split wrongly, or should be, change it under "One act or several?" in the
  artist's Edit.
  *(Untested on devices.)*
- **More songs are recognised** (phone and Companion): the same song on the
  same album when its length is a few seconds off, songs with an ISRC but no
  length, titles with starred-out letters, and "[Extended]" next to "(Extended
  Version)". Songs that were missed before are looked up once more.
  *(Untested on devices.)*
- **Looking things up uses less battery** (phone and Companion). Your devices
  sync once, when the lookup is done, and not after every song; your own edits
  still sync at once. A phone that does the lookup skips songs that only lack
  an ID you never see, and waits while battery saver is on. A laptop on its
  battery looks up only new songs; asking again about the others waits until it
  is plugged in. When a service is away, the song is tried again after 6 hours,
  then a day, 3 days and a week, not every 6 hours for ever.
  *(Untested on devices.)*
- **Choose which device looks songs up** (phone and Companion). A dropdown in
  Settings → Metadata and Tools → Metadata: Automatic, this phone, or a
  computer by name. The choice holds for all your devices, and the device you
  pick is switched on for it. On Automatic the computer does it, and while it
  can't be reached the phone looks up the songs added since, without going
  through the older ones again.
  *(Untested on devices.)*
- **A smaller library, and quieter syncing** (phone and Companion). The small
  copies of covers were in the library file twice; now they are there once, and
  the first start gives the space back (62 MB became 36 MB on a library of
  1,200 songs). The Companion packs what it sends, so a new phone downloads less
  than half as much, and a sync with nothing new is one short question instead
  of three.
  *(Untested on devices.)*
- **Covers and artist pictures in the library** (phone and Companion). With the
  same switch on, small copies of the covers in your files are kept in the
  library and synced, so every device shows them, for streamed songs and
  offline too. Only albums without a cover get one, from Deezer or the Cover
  Art Archive, and artists get their picture, both from the matched song
  rather than the name alone. Music files are not touched. On the iPhone,
  reading the covers in its own files is still to come.
  *(Untested on devices.)*
- **The equalizer and Punch on one graph** (phone and Companion). The line is
  the equalizer, the outline shows where Punch aims, and what Punch is lifting
  lights up as you listen. Drag a point, or tap it to type a value. The bars
  below show how loud each band is against its recent average, and the one on
  top what the output takes back. *(Untested on devices.)*
- **Your own Punch presets**, beside your equalizer ones.
  *(Untested on devices.)*
- **Hold to compare**: hear the song without the equalizer and Punch, just as
  loud, so louder doesn't pass for better. In the Companion it is there while
  songs play on that computer. *(Untested on devices.)*
- **The Queue Roadmap is a road** (phone and Companion), in your accent
  colour. The playing song is an arrow that drives along it, and the next
  songs are stops. Drag the arrow to seek. Up to two grey side roads show
  other ways to go, such as another genre or something calmer: tap one to
  look at it, then **Take this route** or Cancel. The playing song always
  plays to its end. Taking a route turns Auto-Play on and shuffle off;
  **My queue** brings back your queue and both switches as they were.
  *(Untested on devices.)*
- **The road turns with you** (phone and Companion). Take a route and the view
  swings round: the route becomes the road ahead, and your queue bends to the
  side as a road called **My queue**. One tap on it takes you back, and the
  route you left then waits at the side in the same way. Both devices show the
  same roads, and a turn taken on one turns the road on the other. Moving
  playback to the computer takes the way back along. *(Untested on devices.)*
- **Timed lyrics show the line being sung.** It slides to the middle, beside a
  small half-disc in the accent colour (phone and Companion). The others fade
  with distance, rests count down with dots, and songs with word timings
  light up word by word. The lyrics follow your finger on the seek bar and
  follow the computer while it plays there. *Keep the screen on* is in the
  lyrics' ⋮ menu, off by default. *(Untested on devices.)*
- **Covers in the queue**, for every song and not only the playing one. A
  thin line joins them, and each song shows the time it will start, such as
  21:40.
- **A new mini player.** The cover fills its left end, and its outline is the
  progress: two lines run along the top and the bottom from left to right.
  A sparkle by the artist says Auto-Play is on.
- **Hold play/pause in the mini player to go through the queue.** Slide right
  for the next songs, left for the ones before, and stay there to keep going.
  Letting go plays the song on show. This replaces its Next button.
- **The bitrate as it plays** (Android), beside the quality at **Plays on**,
  for songs where it changes, such as FLAC. *(Untested on devices.)*
- **The bitrate as it plays, on iPhone too**, for songs on the phone and for
  M4A streams. Other streamed songs show none, also once they are cached.
  *(Measured on a Mac, untested on an iPhone.)*
- **The Hub fills the screen** (phone). The network is the page now, on any
  screen size and on its side, with this phone in the middle. **Friends**
  have their own view beside Devices and Music: those who play or listen
  with you stand closer, and when there are many the rest are behind a
  number. Things move only when something happens, such as a cable plugged
  in or a friend who starts a song. When nobody plays, it says so. Pull
  down to refresh.
  *(Untested on devices.)*
- **Forget a device**, from the Hub or Settings on any phone or computer. It
  leaves every device's lists as they sync, can't connect until it is paired
  again, and the songs on it no longer count as copies for Free up space.
  Your songs, playlists and plays stay, and pairing it again brings it back.
  It works with nothing connected too. Unpairing a phone now tells the
  computer, and Settings → Devices lists every device with its own menu.
  *(Untested on devices.)*
- **Settings → Devices & Sync, put in order** (phone). A card on top says
  which computer you are on, how it is reached and when the library last
  synced. **Add a computer** holds the three ways to pair. Each device's menu
  has what you can do with it: sync now, its page, test the connection, low
  power, always use, unpair, forget. All of streaming is in one place.
  *(Untested on devices.)*
- **A computer asks for its PIN once.** Not now used to hold for two
  minutes; now the phone asks again only when you look for a computer. A
  phone that has its own computers is not asked by others on the same Wi-Fi.
  *(Untested on devices.)*
- **A computer that no longer knows the phone is left alone.** Away from
  home the phone kept knocking every 30 seconds. Now it stops after three,
  says so, and tries your other computer. *(Untested on devices.)*
- **A computer says when it goes to sleep** (Mac and Linux). The phone shows
  since when it is asleep and hardly looks for it until it is back, which
  spares the battery. It also says when the Companion was closed there.
  *(Untested on devices.)*
- **Stuck on the slow relay? Devices & Sync says why, and what helps**: the
  cable, the phone's hotspot, mobile data or the router. The Companion no
  longer suggests opening a router port on a Wi-Fi that keeps devices apart.
  *(Untested on devices.)*
- **A phone paired again is woken once, not twice**, and by the key it has
  now: its wake ticket could stay with the pairing before. *(Untested on
  devices.)*
- **Hide from Hub.** A phone not seen for a week can be hidden from that
  computer's Hub and the phones viewing it, such as the old record of a
  phone you set up again. Pairing and music stay, and it comes back when it
  checks in. (Raul, #4)
- **The Companion on a Linux desktop is an app now.** The installer adds its
  icon instead of a service that starts at login. It runs while its page is
  open and stops when you close it. Servers without a desktop still get the
  service; `maian server on` makes any computer an always-on server.
  Opening it twice shows the one that runs.
- **Server mode is one switch, on a Mac or Linux** (Settings, or
  `maian server on|off`). Nothing plays there; it does the rest when a phone
  asks. Mai An starts with the computer, comes back after a crash, and keeps
  the computer awake on mains power. Songs you play go first: analysis,
  conversions and file checks wait for them. *Low-power analysis* is gone.
  *(Untested on a Mac.)*
- **A server can download from Soulseek, and so can Linux.** The only
  condition is the same everywhere: the VPN is on, and Mai An checks it
  before every login. *(Untested with a VPN on Linux.)*
- **Sync this device** (phone, Companion, server): one choice per device,
  **Mirror** (every song) or **Independent** (songs added here and songs you
  mark; everything else streams). In which quality is a second choice, with
  what the library takes in each: the files as they are, CD, Opus 256, 192
  or 160, High, AAC 256 or AAC 192. Opus 192 is the suggestion for a phone.
  A bar shows what is here and what is to come. It replaces
  Local, Hybrid and Streamed. Turning on server mode asks which one; a
  headless server takes `maian serve --sync`. The Companion can set the
  phone's choice. Nothing is deleted when you change it.
- **Swap the songs already here** (Android). A switch, off until you turn it
  on: each song whose lossless file a computer or your server holds gets a
  copy in the quality you chose, and the larger file on the phone goes once
  that copy is here whole. Plays, playlists and edits stay, and songs without a
  lossless file keep theirs. It runs on Wi-Fi or the cable, while the battery
  is above 30% or charging, and leaves the song you are playing alone.
  *(Untested on devices.)*
- **Music on an external drive** (server and Companion). The server keeps an
  Opus copy of each song on its own disk, so songs start at once and play
  while the drive sleeps or is unplugged. Songs that arrive meanwhile wait on
  that disk and go to the drive when it is back. The page says when the drive
  isn't connected. *(Untested with a real drive.)*
- **One way to fill a device.** Songs a device should hold are streamed in
  the background from the best device in reach, converted by that device
  when it can, and kept, on the phone and on the Mac. It waits for Wi-Fi
  or the cable, and the phone refuses background copies on mobile data
  whatever Stream songs says. Kept copies below the chosen quality are
  replaced automatically once a better copy is reachable; making copies
  smaller stays a manual Convert copies, which says so when an MP3 or AAC
  would lose quality a second time, or the switch above. Every song that moves shows in the
  stream log.
- **One way to bring a song over.** *Download* on a song that isn't on the
  phone marks it: it comes on its own over Wi-Fi or the cable
  (or on mobile data when Stream songs says Always) and plays by streaming
  until then; a card shows the songs coming in. With *Send to (computer)*
  the computer gets the songs itself, and a computer set to Mirror shows no
  button. On the Companion, *Get it here* became *Download to this computer*.
- **Away from home** (remote link): the relay is chosen again after sleep
  and network changes, the connection says which path it took and why,
  the Mac listens on a fixed port (48945) with a port-forward hint, the
  phone links to the server first, and slow paths stream smaller copies.

- **Songs stream as the original or as a smaller copy** (phone and Companion).
  A smaller copy is the default format unless you pick another. Opus is converted
  while it is sent, so a song starts without waiting for its copy; AAC and MP3 are
  made whole first. Where Opus can't be made or played (an iPhone, an older version
  on the other device), AAC 256 takes its place. Out of the box, songs stream as
  the original on Wi-Fi and smaller on mobile data. Now playing's quality button
  lets you pick; the pick holds for the songs that follow, until you move between
  Wi-Fi and mobile data. On the Companion the music goes on in the old quality
  until the new one is ready, and the next song comes in the new one too.
- **You can see how a streamed song is doing** (phone and Companion). While
  its smaller copy is made, colour fills the quality button; its name
  changes to "Opus 192" when the copy is made. Then a light fills it by how
  much of the start has arrived. A light passes over the button while the
  device is reached. The seek bar's lighter part is what has arrived. Words
  come only for trouble, or once a wait passes five seconds. When the
  original is too much for the connection, one tap switches to the smaller one.
  The quality menu shows on top what plays, and what it is waiting for.
  The Companion's quality button names the file itself, "FLAC 24/96" or
  "Opus 192", instead of an HQ icon.
- **The quality of a song playing on the computer, from the phone.** The
  quality button now works there too: any type and bitrate for songs streamed
  from the phone, or another copy of the song. It plays on while the other one
  is fetched. Needs this version on both. *(Untested on devices.)*
- **The quality and Plays on menus are low, with the choices side by side**
  (phone and Companion): Auto and the file types, and under them the devices that
  have the song. Auto is what "Let
  the app choose" was, and says what it uses now.
  *(Untested on devices.)*
- **Plays on shows the device** (phone and Companion): a phone or a computer,
  not a speaker, and on the Companion its name. While the music moves, it
  shows where it is going. The menu says in one line where it plays, what a
  tap does, or why a device can't be used now.
- **Direct connections first, away from home.** *(Untested on devices.)* Devices tell each other
  their direct addresses inside the encrypted link and try them before the
  relay; the Companion asks your router to open its port (UPnP, PCP or
  NAT-PMP) and says whether it did. Addresses are never published. When
  only the relay connects, songs stream as the smaller copy
  and a notification says so, once. The connection says plainly how it got
  there: "Reached Studio Mac directly at its home address", or "Through the
  relay" with why and each end's NAT and IPv4/IPv6, in Settings and on the
  Network page's link details.

- **A library scan you can follow.** The Library's scan banner says what
  it's doing at every stage (files found, what's new, the song being read,
  saving, tidying up) with time left, and ends with what changed and how
  many songs the phone holds. The page no longer redraws during a scan,
  and scans are quicker.
- **Live progress on Android.** Update downloads carry on in the
  background with their own card and an Install button when ready. Every
  long job's card shows where songs go (phone, computer, Soulseek), a
  phase bar and time left; on Android 16 long jobs get the status bar chip
  (Settings → Permissions → "Show progress in the status bar"). The
  computer's connection is one card that says reaching, connected or what
  it's doing, with **Disconnect**. A send cut off by a lost link offers
  Retry. The dock's activity pill shows transfers with a computer.
- **A new first run** on the phone and the Mac. The phone: welcome, your
  music folder (with why Android asks for access to all files), pairing a
  Mac, Soulseek, notifications, then accent colour and start page. Every
  step can be skipped, and "Skip set-up" ends it at once. The Mac: welcome,
  your music, pairing your phone (moves on by itself once it pairs), and
  notifications. Both link to the project page and GitHub. People who set
  up an earlier version see it once, with their choices filled in.
- **Soulseek in one tap.** The Mai An APK is all you download: the first
  run, Search and Settings → Account → Soulseek install the Soulseek engine
  for you, with progress and a clear message if it fails. If GitHub can't
  be reached, the engine comes from your paired Mac. Soulseek needs
  Android 10 or newer; older phones say so instead of offering it.
- **Together tab** (Android) in place of the Jarvis tab: chats with
  friends, newest first with unread counts, Jarvis pinned on top (when
  enabled), what friends are playing with Listen along, friend requests to
  accept, shared playlists, songs you both have, presets, and the household
  and party at a glance. Set-up stays in Settings. A saved Jarvis start page
  opens Together.
- **Messages between friends.** Plain text up to 2,000 characters, in one
  thread per friend together with the songs and presets you swap. Song
  cards say "You have this", "Probably yours" or "Not in your library"
  (which only opens your own Search). Web links open in the browser; no
  previews are fetched, and download links (magnet, torrent, Soulseek, ed2k)
  stay plain text. Messages ride the same grant as songs; a friend on an
  older Mai An gets them once they update. Read state syncs across your
  own devices and is never sent to friends.
- **Clearer matches** (Together): every song from a friend, in chats, the
  inbox, shared playlists and taste, carries a coloured pill: You have this,
  Probably yours, or Not in your library. A chat shows what that friend is
  playing, with Listen along when you have the song, and the playlists they
  share with you. **Songs you both have** in a chat: how alike your tastes
  are, artists you both play, how many of their songs you have, and their
  most played songs to play from your own copies. **Send a song** from the
  chat: what's playing, or any song in your library, with the typed text as
  its note.
- Settings → Friends keeps set-up only (invites, who sees what, privacy,
  household name); listening along, songs, shared playlists, taste and
  presets moved to Together, with a link there. Friend notifications open
  Together.
- **Together on the Mac** (Companion): a Together page in the sidebar
  with friends' chats (plain text and song cards, Play or Find this),
  requests, who is playing now and Listen along, Jarvis pinned, Send a
  song, Mute, and the ways into Songs, Shared playlists, Taste, Presets,
  Network and Party. Its count shows unread chats and requests. Settings →
  Friends keeps set-up and gains the household's notification switches.
  The Companion notifies about friends only while no phone is in touch; a
  server never does. Muted friends and kinds switched off stay quiet.
- **Friend notifications** (Android): one card per friend on a new
  Friends channel, with a sound. A message shows who and what, with
  **Reply** right in the notification (kept and sent once Mai An runs, if it
  wasn't); a song they sent says so, with **Play** when it's surely in your
  library; a friend starting to play something you have offers **Listen
  along** (at most once an hour each); friend requests and shared playlists
  too. A tap opens that chat or Together; reading a chat clears its card.
  Each kind can be turned off in Settings → Friends → Notifications, and
  one friend muted from ⋯ in their chat; both are household settings. The
  Together tab shows a count of unread chats and requests.
- **Playlists: Add more.** The end of a playlist's page is now the one
  place to grow it: search the library, continue the walk (seed walks), or
  walk from the last song: a fresh walk from whatever is last now, so you
  can add a song by search and steer the walk from it. 5, 10 or 25 songs at
  a time. Works on any playlist you edit, on the phone and the Companion.
  Extend and Add songs left the header and menus, so nothing is offered
  twice.
- **Playlists: a step-by-step smart playlist builder.** Pick what fills it
  from cards with a line each, then its song (the playing one is offered) or
  genre, then size, name and colour, with a summary; on the phone, the first
  songs are previewed before you create it.
- Companion: while library changes move between the phone and the Mac, in
  either direction, the device pill beside the page title (and the phone's
  card on Devices) shows a fuel nozzle pumping into a filling database, with
  "Filling up this Mac · N changes" or "Filling up from this Mac · N changes".
- **Friends groundwork (F0).** Each household gets a friend identity key,
  kept sealed and synced like logins, and a signed list of its devices
  that friends check every message against. A separate friend endpoint
  with its own key speaks only `maian/friends/1`, accepts a short list of
  message types, and limits size and rate. Friends can match a song to
  your own library by ISRC, MusicBrainz, title and length, or fingerprint.
  Nothing shows in the apps yet.
- **Friends on the Companion (F1).** Settings → Friends: name your
  household, show an invite (QR code and link, 10 minutes, sent to the
  device that showed it), add a friend by a link, accept or decline
  requests, rename a friend, choose what each friend can see, and remove
  them. Hide our address (relay only) is on by default for the whole
  household. When a device leaves, the Companion suggests a new friend
  key and friends move to it. The friend endpoint runs only while you
  have friends or an invite is showing. The household server joins the
  roster but never signs it or adds friends.
- **Friends on the phone (F1).** Settings → Friends on Android does the
  same: name the household, show an invite as a QR code or link, scan a
  friend's QR code or paste their link, answer requests, rename, set what
  each friend sees, remove, and turn Hide our address on or off. The
  phone's friend key is sealed on the phone. Friends never wake the
  phone; it answers only while the app runs.
- **Send a song to a friend (F2).** "Send to a friend…" in a song's menu
  in the Library, and in Now playing (with where you are in the song), on
  the phone and the Companion. Add a note if you like. The friend gets the
  song's name and artist, never the music. Their inbox ("Songs from
  friends" in Settings → Friends) plays it from their own library. If it
  isn't there, "Find this" opens Search, and if the match is only a
  guess, "Not this one" undoes it. A card sent while the friend is away
  goes when any device in your household reaches them. The phone and the
  Companion say when a new song arrives. Turn cards off for a friend in
  what they can see.
- **Share playlists with friends (F3).** "Share with friends…" in a
  playlist's menu, on the phone and the Companion: pick friends, and
  whether each may edit. Friends see the song names and play them from
  their own library; songs they lack show greyed with "Find this". A
  smart playlist goes as its rule (never your folders) with its current
  songs, and can't be edited. A friend who may edit can add songs ("Add to
  a friend's playlist…" in a song's menu), remove, reorder and rename;
  their changes go to you, and your copy stays the truth. "Save as my
  playlist" (or "Save the rule") keeps one for yourself. Stop sharing and
  friends keep a copy marked No longer shared. Settings → Friends →
  Shared playlists lists both sides, and the apps say when one arrives.
- **Now playing and listening along (F4).** Friends you allow see what
  you're playing (song name only, nothing else leaves your house). With
  "Listen along" allowed, a friend can follow your playback from their
  own library, kept in step to within a fraction of a second. Songs they
  don't have are skipped and land in their inbox as a song card. Playing
  something else yourself ends it. The leader can stop or hand over the
  choice of songs. Shown in Settings → Friends on the phone and on the
  Companion's Friends page; the server never plays along.
- **Party queue (F5).** Start a party in Settings → Party on the phone or
  on the Companion's Party card: guests on the same Wi-Fi scan a code or
  open a link, search your songs by name, add a few each to the end of
  your queue and vote to skip. They see song names only, never music,
  files or where anything is. You choose what guests may do, remove a
  guest, add an hour, or end it; the link stops working when it ends. The
  server never hosts a party.
- **Taste (F6).** Settings → Friends → Taste, on the phone and the
  Companion: for each friend who lets you see their taste, how well your
  tastes match, the artists you both play, how many of their songs you
  have, and their most played songs to play, find, or walk through, with
  Auto-Play carrying on. The circle's shared favourites show too. Only
  names and counts are shared, and only after you turn on "See my taste"
  for that friend; it's off by default.
- **Presets from friends (F7).** Settings → Friends → Presets, on the
  phone and the Companion: send one of your EQ presets or your Punch
  settings to friends with a note, and save theirs to your EQ or try their
  Punch settings (after a confirmation). Only names and numbers travel. A
  friend can send presets when they may send you songs; that switch is now
  called "Send me songs and presets". Smart rules and seed walks already go
  as shared playlists.
- **One command from code to phone** (Companion, for developers):
  `tool/ship_phone.sh` (or `maian build`) opens the Companion if needed,
  raises +N, builds the phone app, offers it, and follows the phone until
  it reports the update installed. The Updates page's Build button runs the
  same steps.
- **The link library rebuilds itself** (Companion builder): when
  `maian_p2p`'s source is newer than the library the APK packs, or the
  library is missing, the build runs `maian_p2p/build.sh --android` first.
  A switch on the Updates page turns this off.
- **A feel per action (Android).** Settings → Haptic Feedback gives each
  action its own vibration pattern (tick, click, double click, thud, rise,
  fall, spin, heartbeat, success…) so you can tell them apart without
  looking, plus one Strength slider. Each choice plays a sample. Selecting
  rows, shuffle and Auto-Play, playlist changes and finished downloads now
  have their own settings. The Companion can set them too.
- **Soulseek search helps with the text, on Android too.** *(Untested on
  devices.)* Pasted text is tidied (stray dashes, *(Official Video)*) and the
  page says what it searched for, with *Search as typed* to undo it. *Did you
  mean* offers names from your own library for a slip; nothing is searched
  until you tap it.

### Changed

- **Explanations are one short sentence** on the Companion, and on the phone's
  Devices & Sync page. Warnings still say all that is deleted.
- **The Companion's menu is four pages**: Home, Search, Library and Hub, with
  Downloads, Settings and power as icons. Tools is gone as a page: Metadata and
  To review open from Library, Updates and Diagnostics from Settings, and Sound
  from the player.
- **A quieter player bar** (Companion): no small captions, and no count on the
  queue. What they said is in the buttons' tips.
- **Albums open on the newest** (Companion), and the line of numbers over the
  Library is gone.
- **To review asks once for each kind of tag** (Companion): all the years, all
  the artists. Each song is still there one step in.
- **Settings on the Companion are the phone's** (Companion): the same pages with
  the same names, one open at a time instead of one very long page. This
  computer's settings come first, then those of your phone under its name. The
  Phone, Computer and Both filter is gone; what is technical (backup, the
  connection, repairs) is under Advanced.
- **The Hub says less** (Companion): one Sync now, and only the kinds of link you
  have are explained.
- **Home and Library are about the music** (Companion). Home opens with what you
  played last, then recently added, your playlists and new releases, with larger
  covers. Library opens on Albums: just covers and names, with no boxes and labels
  around them, and no Overview page before them. The library's health is in
  Settings → Devices & Sync; a damaged library or a drive that isn't connected
  marks the Settings button.
- **Downloads shows everything that moves** (Companion), as on the phone:
  between your devices, now, and the history by day. The Transfers tab in Tools
  is gone; songs sent to the phone by hand are one line per batch in Downloads,
  where **Send songs to the phone** is too. Dropping files anywhere still sends
  them. Their format and folder are in Settings → Devices & Sync.
- **Soulseek uses the device whose VPN is on** (Companion). With the VPN on only
  on the phone, a search ran on the computer and was refused. When neither has
  one on, the page says so before asking to go online.
- **The Companion's window rests when nothing moves.** A small animation beside
  the phone's name drew the whole window again 60 times a second, for as long as
  the phone was connected. It now runs only while something moves, in few steps.
- **Undo all** in Found for your library is away from Close. Clear history and
  Remove in Downloads say again what they are about to do (Companion).
- **One menu for every song** (phone). Held, a song that isn't on the phone has
  the same menu as one that is. One row says all about having it here: Download
  with its size, Cancel download, or why it can't come.
- **Devices & Sync is one simple page**, the same on the phone and the computer:
  your devices, with a green icon when connected and a red cross when the server
  is lost; the music kept here; and the rest under More. Each row opens to its
  settings. What a device keeps is **Every song** or **Songs I choose**, and the
  phone can pick the quality by itself. A server is optional and nothing is
  switched off without one.
- **Songs on your computer are songs like any other** (phone). They are no
  longer grey: they have a cloud where the format was, and a tap plays them,
  with the rest of the list after them. Shuffle, Play on an album, and playlists
  (in their own order) take them in too. Only a song that nothing connected has
  is dimmed, and says where it is. *(Untested on devices.)*
- **One short menu for every song** (phone): Play next, Queue, Playlist and
  Radio, or Download for a song that streams, then the rest in one list. What
  can't be done isn't shown. Convert for a song that isn't on the phone is under
  Select. *(Untested on devices.)*
- **Plainer words for moving songs** (phone and Companion): **Download** brings a
  song to the device you're on, **Send to** (your computer) puts it there. "Keep
  on this phone" used to mean that and also "never remove this"; for a song that
  is already here it's now **Always keep**.
- **Music on the go uses less battery** (Android). Away from home, playing
  songs that are on the phone kept the connection to your computer open the
  whole time, and an open connection never lets the mobile radio rest. Now it
  closes a minute after nothing needs it. It stays while something moves, the
  computer is in use with the phone, or Stay reachable is on. Opening the
  Companion, or doing something there for the phone, wakes it.
  Songs that stream from your computer come whole with Mai An off screen, the
  one playing and the next, and the connection rests until the song changes.
  Before, they trickled in as they played. A song you skip was fetched for
  nothing; one over 60 MB still comes as it plays.
  The friends connection rests too, also with your computer off: on mobile data
  with Mai An off screen it looks in every 15 minutes, and at each new song if
  a friend may see what you play. With your computer off a friend's message can
  take that long, and a friend can join you just after a song starts. Listening
  along keeps it open. *(Untested on devices.)*
- **Playlists are calmer** (phone). A playlist's page says its name once, with
  Play and Shuffle beside a smaller cover, and nothing is explained twice. Its
  menu is the app's own dropdown, grouped, and the same one when you hold a
  playlist in the Library; "+" is one too. Hold a song for the menu it has in
  the Library, with Move, "New playlist from this song" and "Remove from this
  playlist"; songs are moved by their handle only. "10 more like these", at the
  end of any playlist you edit, goes on from its last song, with Undo; it takes
  the place of "Extend the walk" and its choices. Rebuild asks for the size
  too. Refresh now is gone: opening the playlist does it.
  *(Untested on devices.)*
- **The Companion's playlists follow the phone's.** Cards show the name, how
  many songs and how long. The filter, the sorting and New playlist share one
  row. The ⋮ menu and a right-click are the same grouped menu, with Sort,
  Length or Rebuild where they apply. A song's menu can move it to the top or
  the bottom, or start a new playlist from it, and "10 more like these" is
  beside Add songs. A playlist that fills itself says so in two words, and
  "Edit it by hand" takes the place of "Copy into a new playlist".
  *(Untested on devices.)*
- **Long page titles take two lines** (phone) instead of shrinking to small
  print.
  *(Untested on devices.)*
- **One look for every ⋮ menu** (phone). The menus of the lyrics, a friend's
  chat, a download, a song in a shared playlist and the Library's selection
  open as the app's own dropdown, with an icon for each choice.
  *(Untested on devices.)*
- **Rows that open answer at their chevron** (phone). It turns and sends out a
  soft wave; the row itself no longer lights up. The same in the Library,
  Search, a song's menu, Settings, Metadata and the Assistant. A screen reader
  now says whether such a row is open.
  *(Untested on devices.)*
- **An open artist, album or genre is joined to what is under it** (phone),
  instead of being tinted. A line runs down out of its icon and turns off to
  each album or song with an arrow. It is drawn as the row opens and goes back
  as it closes. Songs and albums sit a little further in, to make room.
  *(Untested on devices.)*
- **A press shows as a small wave under your finger** (phone), in your accent
  colour, instead of a grey highlight over the whole row.
  *(Untested on devices.)*
- **The song that plays has bars dancing in its format badge** (phone) in the
  Library and in playlists, instead of a tint over its row. They dance for a
  few seconds, then stand; they stand while the song is paused, too.
  *(Untested on devices.)*
- **Long jobs are calmer to look at** (phone). The arrow of a transfer and the
  bars of an analysis move as the job starts, then stand while the progress goes
  on. While a scan can't tell how long it takes, a light passes over its bar
  each time it finds something. This also draws less on a long backup or scan.
  *(Untested on devices.)*
- **Genres and countries are found by typing** (phone), in the app's own
  dropdown: for a genre's smart playlist, and an artist's country.
  *(Untested on devices.)*
- **Nothing is looked up by itself unless you switch it on.** That includes
  *New From Your Artists* on Home, which is off until you tick it again in
  Settings → Appearance.
- The Companion welcome page now says “your phone” when pairing, so the
  instructions include iPhones.
- **The Companion's pairing steps match the phone app again.** The QR code is
  under Add a computer → Scan its QR code, and the PIN is asked for after Find
  it nearby. The welcome page, Home and Settings all say so.
- **iPhone notifications, first start, updates and wording.** *(Untested on
  an iPhone.)* Friend alerts now play a sound (respecting friend switches,
  muted chats and quiet burst updates; job summaries stay silent), the app icon
  badge shows unread alertable friend messages and clears when read, tapping
  finished backup, computer analysis, household download and Soulseek filing
  cards opens the matching screen, and old plain finished-job summaries clear
  when the app returns to the foreground without clearing failure/paused
  summaries, friend messages or actionable alerts. First start can open the
  Files folder picker, preserves saved Files folders and shows folder errors
  inline; Settings and Search hide the ineffective *Download on* choice on
  iPhone without altering the household setting; Settings → Updates checks
  GitHub on Android's schedule for newer iPhone releases, keeps discovered
  offers across restarts and opens the releases page; Settings → Permissions
  lists Speech Recognition and appears in Settings search; and Punch help and
  delete errors match iPhone.
- **Punch hits harder and on time** (Android and Companion). It looks 20 ms
  ahead, so the start of a hit is lifted too, and its bands no longer cancel
  each other where they meet. A loud song is turned down a little first, up
  to about 3 dB, so its hits have room to rise. Two new settings: Headroom
  and Between hits. The iPhone keeps its Punch as it was for now.
  *(Untested on devices.)*
- **The equalizer plays what it draws** (Companion). Neighbouring bands added
  up, so all ten at +6 played at up to +8.8 dB. *(Untested on devices.)*
- **A new player** (phone). Play sits at the bottom, with Previous, Lyrics,
  Plays on, Queue and Next in a half circle around it. The quality is a small
  pill at the top right of Plays on; tap it to stream at another quality or
  play another copy. The page follows your finger down, covers follow a swipe,
  and cover, background and names change together. Tap twice on a side of
  the cover to go 10 seconds back or forward. Shuffle, Auto-Play and repeat
  are at the top of the queue; Add to playlist and Send to a friend are in
  ⋮. Controls use your accent colour throughout.
- **A simpler queue** (phone): flat rows, swipe left to remove, hold for Play
  now or Play next, and playback buttons at the bottom. Clear removes what
  is next, keeps the music playing and can be undone. Between List and
  Roadmap, the covers move from their rows to their stops and back, and the
  queue opens on the one you used last.
- **The mini player** (phone): swipe for the next or previous song, which
  moves with your finger. The Previous button is gone.
- Vibration for the old song map is now for the Roadmap: looking at a road
  and taking it. Your choices carry over.
- **A Linux computer with a screen is a Companion**, not the server: songs
  play there. Settings can still make it the server.
- **Fewer connection settings, one rule** (phone; the Companion shows the
  same). Big jobs over a relay or mobile data: what runs by itself (songs
  the computer sends, background copies) waits for a free connection
  (home, the cable, or a direct path on Wi-Fi); what you start yourself
  says what it costs and asks. "Ask before receiving" and "Heavy jobs away
  from home" are gone; tracks the computer sends download on their own
  (the Sync screen's Download still fetches held ones now, after the cost
  question). "Stream from first" is gone too: the household's server is
  asked first, else the best copy; pin a computer under Computers to
  prefer it.

- **Now playing has one set of controls** while you play on a computer:
  the extra computer card is gone; "Playing on Studio Mac" under the title
  opens Plays on.

- **A shorter song menu** (phone): long-pressing a song shows a row of
  quick buttons (Select, Play Next, Queue, Radio, Playlist), then two
  groups that fold open, **Share** (to your computer or a friend) and
  **On this phone** (keep, convert, redownload, remove), with Delete from
  library on its own at the end. A group with one action shows it as a
  plain row.
- **Format badges are outlines** (phone): FLAC, MP3 and the rest are drawn
  as a thin coloured outline with solid letters instead of a tinted pill.
- Android no longer opens the "all files access" settings page on every
  start. It asks during the first run, and later explains why before
  opening it.
- **Now Playing fits landscape and large text** (Android, iPhone): the
  queue and lyrics reflow, Minimize and Queue stay in reach, and lyrics
  follow at once with Reduce Motion.
- **Soulseek says why a session ended** (kicked off the account, network,
  disconnected) on the phone, the engine and the Companion, and a download
  counts as done only once it is filed. The Companion refuses incomplete
  receipts before calling a transfer saved.
- **Old download history stays put:** records imported from older builds
  are kept on their device and no longer synced to others.
- iPhone: follows light or dark mode across tabs, sheets and the player
  (Settings → Appearance → Theme); lists scroll like on the Pixel.
- **Settings are tidier:** the Soulseek page holds its login, where
  downloads go and the default quality; Storage is just the two folders;
  backups (save, restore, send to the computer) are one row in Advanced;
  rarely used options sit under "More options"; the "Accounts" group is
  now "Services"; names are in plain sentence case. On the Companion,
  Downloads and Discovery are one "Online" group.
- Search's source menu shows **Upcoming** (in development) under Soulseek,
  on the phone and the Companion.
- Phone tab switches are smoother: the old tab fades out before the new
  one fades and lifts in, so page titles no longer overlap.
- **Companion Tools is tidier:** four tabs (To review is a button on
  Metadata), compact Transfers, Updates and Diagnostics, and every tab
  fits the window with only its lists scrolling.
- **Companion Hub is calmer:** no explanation line on entry, Add friend
  only on Friends, and Messages fills the window from the top bar to the
  player, with ‹ Hub beside Chats.

- **Jarvis is a chat in Messages** on the Companion, left out of Tools
  (old links, ⌘5 and g j open it there), with a bot icon on both apps
  instead of the J and the phone's pin.

- **Companion Tools › Metadata fits the window:** only the list and the
  inspector scroll, not the whole page. Its controls are tidier: the
  view switcher sits in the Tools tab row, and filters, sorting and the
  sync source are themed dropdowns with counts.

- **Companion Hub home fits the window:** the network graph stays on the
  left and the device details scroll in their card on the right. The
  Friends tile rolls through what friends are up to. Listen along and
  what friends share moved to Party.

- **Together is now the Hub** (Android and Companion). Friends, Party and
  Devices & Sync (was Companion & Sync) are pages of the Hub and left
  Settings; Settings search still finds them and opens them in the Hub, and
  old `#settings/friends` and `#settings/party` links follow them.
- **The household graph on the Hub**: the animated network graph (and what
  streams now) moved from Companion & Sync to the top of the Hub on the
  phone, and beside the household on the Companion's Hub (`g b`).
- **Messages**: chats with friends and Jarvis have their own page, opened
  from the Hub's Messages entry above Party (Companion: `#hub/messages`,
  `g c`), with the unread count on the entry.
- **Devices & Sync no longer has App Updates**: Settings → Updates offers
  both GitHub releases and builds from your computer.
- **No more Network page on the Companion**: it folded into the Hub and
  Tools. The household graph with its inspector (phone health and
  maintenance, this computer's analysis, each link's journal) and "Worth a
  look" now open the Hub (`9`, `g n`, `g b`; `#hub/health`, `#hub/care`,
  `#hub/offload`); Transfers, Updates and Diagnostics are tabs of Tools
  (`0`, `g t`, `g u`, new `g e`; `#tools/transfers`, `#tools/updates`,
  `#tools/diagnostics`). Old `#devices/…`, `#network` and notification
  links land in the new places. Device warnings badge the Hub; unseen
  reports and updates badge Tools.
- **Settings regrouped (Android).** Listening, Library, Accounts, App. The gear on Search and Jarvis now opens Settings at the
  top instead of jumping to Authentication or AI Assistant.

- Android playlists: each playlist in the list is a card with a big cover and Play/Shuffle beside the name; the "Seed walk"-style label is gone (a small sparkle badge marks smart ones). On a playlist's page the cover is bigger, with Play and Shuffle to its right. Add songs and Extend the walk are also in the playlist's ⋯ menu, next to Rebuild.
- **Large page titles (Android).** Every page opens with a big title in
  the same row as the icons, which shrinks into the top bar as you scroll. Long titles
  shrink to fit instead of being cut off, and counts sit under the title.
  Tap the title to jump back to the top. The title slides in when you
  switch tabs and reads as a heading to screen readers. Chats, playlists,
  QR pairing and the Soulseek pages now use the same top bar. Phones in
  landscape keep the compact bar. Log: docs/LOG_5.3_FIXES.md (P1–P10).
- **Phone Hub redesigned.** Friend activity is one compact card on top
  that rolls through requests, listening along and what friends play (it
  hides when there's nothing). The network sits under it, then four tiles
  with just an icon and a name: Messages, Friends, Linked and Party. A
  small floppy disk, green with a check or red with a slash, shows whether a friend's song is in your
  library. Shared playlists, songs in common and presets moved to the
  Friends page. Log: docs/LOG_5.3_FIXES.md (R1–R6).
- **Fewer settings rows, more dropdowns.** Adding a friend, friend
  notifications, invite length and the Linked page's extra actions (QR,
  computer's page, manual IP, unpair) are each one row with a dropdown;
  every picker in Settings opens a dropdown at the row instead of a sheet.
  Log: docs/LOG_5.3_FIXES.md (S1–S6).
- **Tidier Settings.** The Database page is gone: acoustic analysis lives
  only in Audio & DSP (with Recompute the map and Rebuild all under More),
  and the wipes are one "Reset…" dropdown in Advanced. Cache clearing is one
  row, the config.toml editor opens on its own page, Library views and
  Search-before-you-type are one ticked row each, "Show Jarvis in the Hub"
  moved to AI Assistant, and About drops its feature list. Log: docs/LOG_5.3_FIXES.md (M1–M8).

### Fixed

- **Manage in browser** (was *Open its page*), on a computer's card on the phone, shows
  only while that computer lets other devices open its page.
- **A failed download is told once.** The mark over the tabs ("1 failed") came back
  each time the phone app was opened, for failures already shown. They stay listed on
  the Downloads page.
- **The phone's Hub no longer shows a card for a song that streams.** It could stay
  after the stream had ended. Friends' requests and listening along keep theirs.
- **Albums are counted like tracks and artists.** With one song on the phone, Health
  & Charts in the Companion and the numbers in the phone's Search said 670 albums:
  those of the whole household. They now count only albums with a song on the phone.
- The quality shown in the player changes with your pick, on the phone and in the
  Companion's player. It kept naming the original file, and its bitrate, until
  later; and a song already here whole ignored a smaller pick.
- **The Gemini key stays out of settings text and new backup files.**
- **A sort picked in the Library is kept**, as one picked in Settings is.
- **Audio & DSP on the Companion opens the equalizer**, without a page between.
- A song removed from the phone no longer shows as waiting, or downloads again.
- A download on your computer shows on the phone how far it is, in percent. A
  single song said "0 of 1" until it was done.
- **The Companion remembers when each device last synced** after it restarts. It
  said it was waiting for a phone that was connected.
- **Auto-Play and stations work with songs you stream** (phone). They only knew the
  songs stored on the phone, and said a streamed one was not analysed. They now
  choose from the whole library, and keep to the phone's own songs while
  nothing can stream.
- **Stations start on a new install** (phone). A library made by this version
  lacked a mark they look for, so none ever opened.
- **Jarvis no longer calls a streamed library empty** (phone).
- **A new release opens a search for its artist too** (Companion). The phone sent
  only the title. Needs this version on the phone.
- **To review counts each question once** (Companion), not once for the computer
  and again for the phone.
- **"1 change on the way" no longer stays** (Companion) because a device said it
  was online.
- **Lyrics open at the line being sung** (phone and Companion). Opening them, or
  coming back to them from the queue, could leave them at the start of the song
  until the next line. Turning the phone keeps the line in its place too.
- **Songs a phone streams have their covers on the Companion**, in the roadmap
  and the queue. They light up in the Library while they play, and can be added
  to a playlist from the queue.
- **A song's page names devices**, not their codes, in its listening and history.
- **Soulseek starts on Linux.** The engine wants a private folder for its
  connection and got one the user's group could write to, so every login
  ended in "No element". A failed start now says why.
- **The Companion sees your VPN on Linux.** The check expected field names the
  system's `ip` tool does not write, so it refused WireGuard VPNs such as
  Proton. What it accepts is no looser: all public traffic must go through
  the VPN.
- **An app installed by hand is no longer replaced by an older one** (phone). A
  computer still offering an earlier build of the same version asked to
  install it over the newer one.
- **Clean, gapless sound in the Linux window** (Companion). Songs played on the
  computer clicked a few times a minute and lost about a second; now each starts
  on the last sample of the one before. Needs ffmpeg.
- **The Companion's app icon opens the running one at once** (Linux). Its request was
  refused, so it tried to start a second Companion first.
- **Songs start sooner on mobile data** (phone and Companion). The first part
  asked for is about a second's worth of what the connection carries, instead of
  up to 512 KB. When the phone can't convert a song, the computer plays the
  original at once instead of asking three times, and it stops waiting for a
  lost part after 20 seconds, not 30. *(Untested on devices.)*
- **Songs that only the computer has get the same care** (Companion). Their
  tempo and mood were never worked out and their lyrics never looked up, as
  phones do that for the songs they hold. The computer now does it by itself,
  one song at a time, where filling in what songs lack is switched on.
- **Greek songs are found online.** Shops sell many in Latin letters ("Svise To
  Fegari" for "Σβήσε το φεγγάρι"), and both are now known to be one song. A
  track number in front of a title and an English translation behind it no longer
  get in the way; your titles stay as they are.
- **A long download can be left alone** (phone). It goes on with the screen off,
  picks up by itself after the Wi-Fi drops, and stops with a clear message when
  the phone is full instead of failing song after song. *(Untested on devices.)*
- **Fewer songs listed twice.** Two copies of a song are compared again once the
  lookup online knows more about them, and a new computer remembers which file
  was which song on the old one instead of asking again.
  Another edition of the album, a longer list of artists or a missing artist no
  longer makes a second song of the same recording.
- **Forgetting a device says what goes with it** (Companion, Settings →
  Household): how many songs are only on it.
- **Cancel on the Companion's Library page stays cancelled.** The songs used to
  start again within a minute.
- **Cancelling downloads from your devices really cancels them** (phone). They
  used to start again by themselves. A song that couldn't be fetched now says why
  and has **Try again**; before, it silently waited until you restarted the app.
- **Select in a song's menu keeps the songs you had ticked** (phone). It used to
  clear them all.
- **FLAC inside an M4A is recognised** (phone, Companion and server). Some
  shops sell lossless songs as FLAC in an `.m4a` file. They were taken for AAC:
  shown without their quality, never made smaller for a phone or a slow link,
  and not counted as the lossless copy of a song. Now they are FLAC, with their
  bit depth, rate and length. The next scan reads the ones already in your library once
  more. AAC and MP3 files stay as they are, as before.
  *(iPhone: untested on a device.)*
- **The Companion's installer refuses options it doesn't know.** `install.sh`
  with a mistyped option, or `--help`, installed the latest release over what
  was there. Now it changes nothing, and `--help` lists the options.
- **The PIN can't be guessed.** After five wrong PINs pairing pauses: a minute
  the first time, then longer, up to a day. A new PIN on the computer, or
  `maian pin --new` on a server, opens it again at once. Before, every PIN could
  be tried in under a second by anything on the same network.
- **A folder's scan no longer stops when the app saves something meanwhile.** It
  ended with "database is locked" and left songs out until the next scan. Edits,
  syncing and joining the same song on two devices could fail the same way.
- **No second copy of a song you already have.** With Mirror on, a device could
  fetch another device's file of the same recording before the two were known to
  be one song, and then kept both for good. It now waits until they are joined,
  or until you say in To review that they are two songs.
- **No broken picture in Now playing** (Companion). A song without a cover
  shows the note there too, and the small pictures on Home, in Metadata and in
  Edit show a stand-in when one is missing.
- **A server you can rely on** (Companion). An unplugged drive no longer looks
  like an empty library: its songs stay listed, and nothing is written in its
  place. Songs stop coming before the disk is full and go on once there is room;
  the page says why they wait. A server reads its files again, a few each night.
  One that went bad is replaced by a good copy from another device, and you are
  told when there is none. A file that disappeared comes back too. How it works:
  [PLAN_HOME_SERVER.md](docs/PLAN_HOME_SERVER.md).
  *(Tested on one computer, not with a real drive.)*
- **The phone and the Companion agree on what plays.** While the computer
  plays, the phone's queue is the computer's: songs added, moved or removed
  and roads taken on either show on both. Coming back to the phone, playback
  goes on exactly where the computer was, with the same songs and the same
  way back; before, the phone went on from its own older copy. Songs the
  computer can't play keep their place, and a long or shuffled queue comes
  back whole. Buttons pressed on both at once, a network that drops and an
  app closed in between end with the same song on both. Needs the new version
  on both; with an older one it works as before.
  *(Untested on devices.)*
- **Moving to the computer right after tapping a song** takes that song
  along. The tap could cancel the move halfway, with the queue left paused on
  the computer.
  *(Untested on devices.)*
- **Songs convert much faster on Android for a weak connection.** The phone
  waited on its audio chip for every small piece of a song and then checked
  the whole copy once more, so a song could take one to three minutes to
  start on the computer. It now waits only when there is nothing to do, and
  stays awake until the copy is made. Downloads keep the full check.
  *(Untested on devices.)*
- **Skipping songs no longer blocks the ones after them.** Songs skipped
  while they were still coming are called off on the phone too; before, each
  one held up the next. When a song can't come, the queue goes on to the next
  one, three times at most, unless the phone itself says no.
- **The first song after the phone slept no longer fails** with "isn't
  reachable" (Companion). The phone was asked for the song a moment before it
  had said what it can do, which over mobile data was too soon.
- **The Companion's player always shows the song you chose.** While a new
  song was being fetched, the last one could go on under the new title.
- **Playing on the computer, controlled from the phone:** the seek bar and
  Pause no longer jump back, a song picked on the computer has its cover, and
  the quality shown is that of the stream, not of the phone's own file.
  *(Untested on devices.)*
- **The Companion's player no longer goes missing.** After something had
  played on the computer, a reloaded page hid the player while the phone was
  playing, and with it the way to switch back to the phone.
- **Soulseek no longer crashes now and then while disconnecting** (Android
  and Companion). It could happen when another user left at the same moment.
  *(Untested on devices.)*
- In the Companion Hub, Backup and database buttons move below the text
  when the panel is narrow, keeping the description readable.
- **Streaming from a phone to Companion** (Android and iPhone). The phone
  could discard the AAC copy it had just made before Companion received
  the first part of the song. It now keeps the four most recently used
  copies even when their file times match.
- **A streamed song that is whole here plays without the other device**
  (Companion and phone). For a moment after a song started, the Companion
  could say the phone isn't reachable, and an app stopped at that moment
  fetched the whole song again. Clearing streamed songs no longer leaves an
  empty one behind.
- **Pick a photo** on Android says so when a picture can't be read, as on
  iPhone. Nothing happened before. *(Untested on devices.)*
- **Pictures no longer flicker when an artist opens or closes** (phone). Every
  row below it was thrown away and made again, twice per tap; now the rows stay
  and only move. Albums and Genres use the same list, so they gain too.
  *(Untested on devices.)*
- **Artists and Albums no longer go through the whole library for every row**
  (phone). Songs are sorted out by artist and album once, when the library
  changes. The larger the library, the more it saves.
- **Adding, moving or renaming music no longer reads every file on the phone**
  to count the songs of an artist or album. In a library of 20,000 songs, a
  full recount took over a minute on a computer; now under a second.
  *(Untested on devices.)*
- **The Library redraws only the row that changed** (phone). Opening an artist,
  ticking a song, or playing and pausing redrew every row on screen.
  *(Untested on devices.)*
- **The Companion's Metadata page works again**: its right side stayed empty,
  and Edit tags and Change album artwork stayed on "Loading". The Back button
  on To review shows its arrow, Playlists no longer says "synced 20812 d ago"
  when no phone has synced, and the song table scrolls in a narrow window.
- **Soulseek no longer says "You left Mai-An" while you are in it** (Android).
  When Android had closed the app's screen but kept the app alive, as with
  *Stay reachable*, opening it again didn't tell Soulseek, so every search
  logged in and disconnected at once. *(Untested on devices.)*
- **A short look at another app keeps you on Soulseek** (Android), such as
  one at your VPN. It disconnects after half a minute away, or once the
  files that are moving finish. Losing the VPN still ends it at once.
  *(Untested on devices.)*
- **The Linux installer no longer says libusb is missing when it is there.**
  It then offered to install what the computer already had.
- **The phone finds your computers faster**, at home and away. It tried the
  cable, each home address and the way in from outside one after another; now
  it tries them together and takes the best that answers. Away from home it
  also tries up to four of your computers at once, so one that is switched off no
  longer holds up the others. *(Untested on devices.)*
- **Less battery spent looking** (phone). It searches the Wi-Fi often for half
  a minute, then every 15 seconds, and not at all on mobile data unless its
  hotspot is on. *(Untested on devices.)*
- **The phone's connection to friends rests in the background** while a
  computer of yours is linked and answers friends for you. It stays open while
  you listen along or a friend can see what you play, and opens when you have
  something to send. *(Untested on devices.)*
- **Songs over a weak connection arrive in smaller pieces** (phone and
  Companion). Pieces were always 512 KB, and one that took over 30 s was
  thrown away whole, so on a bad line a song never started. The size now
  follows the connection, and a retry carries on after the last piece that
  arrived. *(Untested on devices.)*
- **The phone stops sending what the computer gave up on.** Abandoned pieces
  went on for up to three minutes and held up the next ones. *(Untested on
  devices.)*
- **A weak connection is called that.** A song that can't get through says
  "Connected directly to Pixel 8, but the connection is weak" instead of "The
  phone did not answer", and so does the connection's status line.
- **The player stays smooth while a song loads** (phone). Every bit that
  arrived sent the whole queue to the system again (350 kB for a shuffled
  library of 1,200 songs), built the page twice and started fetching the next
  song over. Now only real changes do. While songs play on the computer, the
  page is no longer built again every second. *(Untested on devices.)*
- **The system's queue after moving, adding or removing songs** (phone) was
  briefly in the wrong order.
- The quality in the player is looked up again when it wasn't found at first,
  instead of staying blank for the whole song.
- **Queue and lyrics timing** (phone): the queue lists every song, a very long
  title no longer pushes the buttons off the screen, and the time shown is no
  longer up to a second late.
- **Lyrics stay on time after a seek or a pause** (phone). In MP3s of variable
  bitrate a seek could land up to a second or more from the time shown, and the
  lyrics ran early from there. On Android the time also follows the sound more
  closely after you press play, seek or change to Bluetooth.
  *(Untested on devices.)*
- Moving one of your songs below an Auto-Play song no longer puts it on hold.
- **App updates from the computer take the direct path.** A download that
  starts on a relay first looks for a direct one, follows the phone to Wi-Fi
  or the cable, and carries on by itself after a drop, also with the app in
  the background. Before, moving to a better path ended it.
- **Building the phone app cleans up after itself.** A cancelled or failed
  build puts the build number back; quitting ends the build and Gradle; and
  half-made copies are deleted. The page says when this computer lacks Mai
  An's signing key, since phones refuse builds made without it.
- **No Companion left running (Linux).** It ends about 10 seconds after its
  last page closes, however it was started, unless you started it from a
  terminal or as a service. One that hangs while stopping ends after 10
  seconds, and `maian quit` (or `maian stop`) checks that it is gone.
- **The Hub shows every device.** Long names were cut off at the edge, a
  link's words covered the device above it, and a narrow window shrank it all.
- **A nearer relay when there's no direct link**: the computer could settle on
  one across the ocean on networks that block part of its search.
- The Companion no longer says a working relay doesn't answer, and says when
  the Wi-Fi keeps your devices apart.
- **Pair with QR code** on the Companion's Home page shows the code; before,
  it appeared only in Settings.
- **Moving playback between the phone and the computer is confirmed.**
  *(Untested on devices.)* The one playing stops only once the other has
  taken the queue, so a refused or failed switch leaves the music where it
  was. If the computer can't be reached, *This phone* still brings the music
  back.
- **iPhone: seeks land where they say in FLAC and bare AAC files on the
  phone**, and the lyrics with them, as in MP3. Streamed songs still seek
  approximately, also once they are cached, unless they are M4A. *(Measured on
  a Mac, untested on an iPhone.)*
- **Bare AAC files (`.aac`) stream on iPhone.** They failed to open, and the
  queue stopped there. *(Measured on a Mac, untested on an iPhone.)*
- **iPhone on its side, and with large text**: pages keep clear of the island,
  Library rows and the pairing dialogs grow or scroll with the text, a wrong
  PIN is said where it can be seen, and the pill-shaped switches take a thumb.
  *(Untested on devices.)*
- **iPhone: Sync names Personal Hotspot**, where it used to name a cable that
  carries nothing there by itself. *(Untested on devices.)*
- **iPhone: the Connection and Streaming ⓘ say what is there.** The
  Connection sheet points at More › Manual IP connection (it named a row
  that had moved) and says the Mac is reached from anywhere once paired by
  QR code; the Streaming sheet says what counts as metered on an iPhone:
  mobile data, a Personal Hotspot, or a Wi-Fi in Low Data Mode.
- **The link comes back when you open Mai An.** After it paused to save
  battery (15 minutes in the background with nothing playing), opening the
  app reconnects at once; it no longer pauses while the app is on screen,
  and the 15 minutes count from leaving the app.
- **A song keeps playing when the path changes.** Pulling the cable, or Wi-Fi
  giving way to the relay, no longer stops a streamed song after a few
  seconds: its next piece comes over whichever path the link is back on
  (up to 20 seconds).
- **A song tapped while the link comes back waits for it** (up to 8
  seconds, "Waiting for the computer…") instead of saying "Not connected"
  straight away. That works from the notification or a headset button too,
  and plugging in the cable connects even with Mai An in the background.

- **Stream songs "Always" no longer turns itself back to Wi-Fi only.** Two
  parts of the app saved settings at the same time and one dropped the
  other's change; picking a sync choice also reset it.

- **Playing a phone-only song on the computer over the remote link.**
  The cost question now comes back straight away, the computer copies only
  the song playing and the next one ahead (not the whole queue) and lets
  playback go first, and a stall gets one retry before the song is skipped.
- **Update progress over the remote link.** When a phone downloads an
  update from the computer through the relay, the Companion's bar now
  follows what has actually reached the phone (it used to race ahead and
  call it finished while megabytes were still on their way), and the
  phone's time left is right after a download resumes.
- **No more ghost "Phone"** in the network: the Companion no longer lists
  local requests that don't say which device they come from.
- **Network graph labels** ("cable · 3 ms") stay between the two devices
  instead of running over a device's name.
- **Companion no longer stops** when a connection drops while it is still
  starting up.

- **Messages between friends work better and look like a messenger**
  (Android and Companion). Each message you send shows how far it got:
  🕓 sending, ✓ waiting for them, ✓✓ delivered, ⚠ not delivered. Tap or
  click a waiting or ⚠ message to see why and try again. Messages show the
  time they were written, with day headers, an unread line, grouped
  bubbles and a jump-to-latest button. "Earlier messages" loads older
  ones. Sending no longer waits on the network. A full inbox now tells the
  sender instead of dropping the message. On the Companion, song cards no
  longer show up as presets, the chat no longer jumps while you read or
  type, and you can write before your friend's device has said hello.
  Log: docs/LOG_5.3_FIXES.md.
- **Messages no longer take 15–20 seconds to arrive** when a friend's
  Companion is asleep: the device that answered last is tried first. The
  phone shows the delivered ticks right away.

- **Friends no longer claim the link library is missing at start-up**
  (Companion and Android): before the catalogue opened, Together and the
  Friends page said friends can't run here, and the Companion's page stayed
  that way until reloaded. They now say friends are starting, and redraw
  once they're up.
- **Raise build number** now raises `kAppBuildNumber` in the app too, so
  the build the phone reports matches its APK.
- **A phone that is asleep hears of a new build at once**: offering one
  wakes it when it isn't linked, instead of waiting for its next check.
- Android: long pop-up menus (a playlist song's options) were cut off at half the screen, hiding "Remove from this playlist". Sheets now grow to 90% of the screen and scroll when longer.

- Companion: a smart playlist's header showed its sparkle icon unsized, so
  it filled half the page beside a tiny cover. The icon is small again, the
  cover is larger, and walk actions (Rebuild, Size, Make plain) sit in one
  Walk menu beside Play and Shuffle.
- Companion: an open playlist fills the page; the list of playlists beside
  it is gone. All playlists, or the browser's or mouse's Back, returns to
  the grid.
- Phone: a playlist's cover tried only its first four albums for art, so it
  often fell back to the icon; it now tries a dozen and takes the first four
  with art. The fallback icon is smaller.

- Search no longer crashes ("Too many elements") when a search finishes
  while it is putting the list back where you left it.
- The Companion can use the household's Soulseek, Qobuz and Deezer logins
  again with a phone paired before 5.0. Such a phone's household key was
  refused, so the synced logins stayed sealed on the Mac. The Mac now also
  says what is missing: no login set yet, or one that opens as soon as a
  phone or computer links.

### Removed

- **Report a problem** (phone). It only ever reached a page on your own computer.
  Errors the phone catches still land there by themselves, under Diagnostics.
- **The older ways of looking artists up**, now that missing details fill
  themselves in: *Sync* with MusicBrainz, AI research (also Jarvis's), the
  pass at every start with its setting, the phone's own artist picture
  search, and *Find on MusicBrainz* in the Companion. Editing by hand stays,
  and so do the suggestions from your files' genres.
- **Dynamism**, on the phone and in the Companion. Punch does the same work
  hit by hit instead of turning the whole song up. Analysing new tracks
  stays: Auto-Play and the Acoustic Network use it.
- **The song map in the queue** and its Distance slider (phone). The road took
  its place.
- **Qobuz and Deezer, deprecated and removed from every app** (Android,
  Mac Companion, server). They used private APIs that the services'
  terms don't allow other apps to use, even for subscribers, and Deezer's
  streams were decrypted. All of it is deleted, not hidden: the clients,
  stream decryption, logins, quality tiers, previews, the Qobuz metadata
  lookups and cover search, Jarvis's online-search tools, the Android
  download VPN service, and the Companion's own Qobuz/Deezer search and
  downloads. Search covers your library and Soulseek. On first start, Qobuz
  and Deezer logins are deleted from the device's vault and `config.toml`,
  and cleared from the household's shared logins for every device. Past
  download history keeps its rows. New releases and artist pictures still
  use Deezer's free public API, which needs no account. Older releases stay
  on GitHub as history but are unsupported. Plan:
  docs/archive/PLAN_REMOVE_STREAMING.md.
- The "Streamrip Downloader" feature card in onboarding (now "Soulseek Downloader").
- **The old ways of moving songs, now that Keep does it.** The phone no
  longer uploads songs to the computer (*Send to Mac* and its *Sending to…*
  card), and the computer no longer sends songs the phone asked for:
  each device keeps songs through its own fill. The computer no longer
  asks before streaming a song from the phone, since the phone answers or
  says why not. A phone older than 5.3 can't ask the computer for songs.
- **iPhone: no more Retry rows for retired catalogue downloads.** Downloads
  from the removed Qobuz and Deezer sources that never finished no longer come
  back at start or on return as *Unfinished* rows with *Retry*, since they
  can't be retried. Their receipts and your local download history stay on
  the phone.

### Security

- The household tunnel now refuses keys on a deny list, even while pairing
  is open, so a friend's key can never get in.
- **iPhone release builds stop on the builder's home folder.** The
  unsigned `.ipa` script checks the staged app for personal build paths
  (debug stabs, `App.framework`'s `file://` URL; also URL-encoded, UTF-16
  or gzip/zlib-compressed) and stops before writing anything if it finds one or can't
  inspect a file (a FIFO or other special file in the built app is refused
  before staging, instead of hanging the copy); earlier outputs are left as
  they were (the `.ipa` and `.sha256` are replaced one after the other, so
  check the pair with `shasum -c` after an interrupted run). Build from the
  neutral layout in docs/IOS_SIDELOADING.md, which includes the Rust
  toolchain setup. iOS release tooling only.

## [5.2.2] - 2026-12-16

Downloads you can always find, a calmer Search, and a redesigned
Companion: a top bar instead of the sidebar, a new Library, metadata and
lyrics editors, and a simpler Network page. Search and downloads plan:
docs/archive/PLAN_SEARCH_DOWNLOADS.md.

### Added

- **Metadata editor on the Companion.** Tools → Metadata is a split-pane
  editor: browse the catalogue by album or track, edit tags for many songs
  at once, and set cover art from the Mac that reaches the phone too.
- **Timed lyrics studio on the Companion.** Edit synced lyrics: shift the
  whole file with an offset, tap along to time each line, or mark a song as
  instrumental.

- **Downloads page & household history.** Dedicated Downloads page on both
  apps (pushed from the dock capsule or Soulseek sheet on the phone; from
  the Downloads button on Home on the Mac) with **Now** and **History** sections. Household-wide
  download history (newest 50 records, one per Get, including failures with
  reason and Retry) syncs via `sync_log` (`download_record`) and works on the
  Mac even when the phone is away. Legacy `history.json` entries are imported
  once on startup.
- **Unified Source & Downloads capsule.** One dock capsule replaces the
  stacked Soulseek pill and download card on the phone (and the floating bar
  on the Mac): left half shows the selected source (stays up for Qobuz and
  Deezer), right half grows sideways during downloads with a deterministic
  progress ring, tabular figures, `✓ Done` hold/collapse, or warning-tinted
  failure state until tapped. `ActivityPill` now shows DSP analysis only.

### Changed

- **Calmer Search header & no Sort button.** Removed the result count caption
  on both apps (and the Mac landing sentence), replaced by a compact
  `Filters hide N · Clear` link only when filters hide rows. Removed the
  duplicate Sort button from the header on both apps; Sort lives inside
  Filters, non-default sorts count on the Filters badge, and Clear resets sort
  to Best match.
- **Scannable Search titles, breathing space, and motion.** Shared
  `MediaRow`/`ExpandableTile` gained `RowLook.search` (16 px titles, 72 × text
  scale row height, single inset, Library unchanged) with Soulseek source
  counts moved into the subtitle. On the phone, the source chip moves into the
  search bar, progress/preview banners overlay without jumping the list,
  expanded albums/folders/artists render as one softly tinted animated group,
  skeletons match real row height, and Back-to-top moves to bottom centre. On
  the Mac, Search uses keyed DOM reconciliation (no whole-list redraw flicker),
  animated grouped expansion, scroll-reveal instead of "Show more", and 60 px
  rows with bottom clearance for the capsule.
- **Companion: top bar instead of the sidebar.** Pages, Settings and the
  Power menu sit in one segmented bar at the top, with the same icon and
  title on every screen. Search is part of Home, with a larger search box;
  the offline notice moved into the top bar. Quit no longer asks to confirm.
- **Companion Library redesign.** Collections are equal tiles, playlists
  are tiled and live inside Library, and the right-click menu uses
  submenus. Metadata, To review and Jarvis moved under Tools.
- **Companion Network page in three tabs.** The graph animates the link
  and picks a node or link to inspect it, in place of the summary cards;
  phone and Mac tools are docked into their nodes.
- **Livelier status icons.** Charging batteries, the connection transport
  and the multi-device pill animate on the top bar, Devices and Health.

### Fixed

- **Companion uses less CPU.** Pages no longer redraw whole cards, restart
  charts or poll on every heartbeat; Network redraws only the open tab;
  "New from your artists" stops flickering.

## [5.2.1] - 2026-12-14

5.2 is Search: one list that looks like the Library, one quality choice
for every source, and downloads that can run on a Companion instead of the
phone, Soulseek included. 5.2.0 was never published; 5.2.1 is the first
5.2 release. Plan and step log: docs/archive/PLAN_5.2_SEARCH.md.

### Added

- **Download on a Companion.** The quality sheet and the Get button say
  where a download goes ("Get · High · on Studio Mac"). "On:" lists this
  phone and the Companions that can download from that source; Settings →
  Search keeps a default per source. The job is kept in the library, so the
  phone may leave; the songs arrive like any other and sync back. A job for
  a computer that is away says "Waiting for <name> to come online" and can
  be moved to this phone in one tap.
- **Soulseek on the Mac.** The Companion's Search page searches Soulseek
  with its own engine and downloads into its library, through the Mac's VPN
  (checked before every job and on every network change). When the Mac is
  online, the phone searches through it.
- **One quality choice for every source.** Soulseek gets the same tiers
  as Qobuz and Deezer. Whatever a source gives is converted to the tier, on
  the phone or the Companion, checked, tagged and named like every other
  download. Each device can keep its files in its own format (Keep files
  here as, under Sync), and Convert… turns library songs into another
  format.
- **Fewer taps for an album.** The same release shared by several people
  is one result ("Album · FLAC · 7 sources"); the best source is picked for
  you, Choose source… and Try someone else are in the long press.

### Changed

- **Search looks like the Library.** The same header, rows, selection,
  long-press menu and inline albums and folders. No more pages: the list
  loads more as you scroll, and Soulseek results stop jumping while they
  arrive. One downloads list for every source and device. Messages say
  what is happening and what to do.
- **Soulseek is online only while it works.** On the phone and the Mac it
  logs in for a search or a download and out soon after, and it goes off
  when the Mac sleeps, locks, changes user, closes its window with nothing
  to do, or loses the VPN. Before logging in, each app asks the others
  whether they are already on Soulseek with the account, and offers to use
  that one or take over. A session kicked off by another login stays off.
- **The server never searches or downloads.** Qobuz, Deezer and Soulseek
  run on the phone and on Companions only, by role; a Linux computer is
  always the server. The server only passes logins on sealed and cannot
  read them.
- **One login per household.** A Qobuz, Deezer or Soulseek login entered
  on the phone or in the Companion's Settings → Logins works on every phone
  and Companion of the household; changing or removing it anywhere changes
  it everywhere. Logins are kept in the shared library, sealed with a
  household key that only paired phones and Companions hold. Logins already
  on a phone move over by themselves.
- **The Companion searches Qobuz and Deezer itself.** With its own login
  and VPN, the Mac's Search page no longer needs the phone; the phone is
  used only when the Mac can't search.
- **Downloads keep the Mac awake** until they end, like analysis and
  sending.

### Fixed

- **The Companion's Library toolbar loses its Folders… button.** Folders
  and drives stay in Settings.
- **The Companion's Library no longer flashes its covers.** It redrew
  every row, covers included, whenever anything was written to the library,
  about once a minute even when idle. It now redraws only when the rows
  change, and rows that stay keep their cover.
- **To review lists real questions only.** A file that knows a tag the
  library lacks (ISRC, album artist, disc number, composer) fills it in
  without asking, and a file that names only some of a field's values
  ("Hip Hop" for "Hip Hop;Trap") isn't a disagreement. The hundreds of
  items this left in the list are settled once, on the first start; the
  filled-in tags then reach every copy.
- **Two copies of one song no longer split silently.** Same artist, title
  and album within 5% of each other in length (an AAC copy a few seconds
  shorter than the FLAC) now asks in To review instead of becoming a second
  song; pairs already split are listed there once.
- **One Log on the Companion's Activity tab.** "Streaming now" is gone,
  and the Link journal is part of the Log: filter by kind (Activity or Link
  logs) and by device, then copy or clear what's shown.

## [5.1.1] - 2026-12-12

Messages move to the operating system: the phone and the Companion stop
drawing their own pop-ups and send real notifications instead. Plan and
step log: docs/archive/PLAN_NOTIFICATIONS.md.

### Added

- **The Companion sends macOS notifications.** They carry its own name and
  icon, and clicking one opens the page it is about. Things the Companion
  notices while no page is open are said too: a song that could not be
  fetched, a scheduled backup that failed, a new release on GitHub, and the
  phone going away and coming back.
- **Stay reachable shows the link in use.** Its notification says which
  computer the phone is connected to and over what (home Wi-Fi, the cable,
  direct over the internet or through which relay), the round trip, what is
  moving, the last library sync and how long it has been connected. When
  not connected it says why and offers Retry now.
- **Notification buttons.** Undo and Install are buttons on the
  notification itself.
- **"Notifications are off."** When the phone or the Mac blocks the app's
  notifications, a card says so and opens the setting that turns them on.
  The phone also has a Messages row in Settings.

### Changed

- **No more in-app toasts.** Every message the phone app and the Companion
  page used to show inside the window is now an OS notification, sent once.
- **Form mistakes show under their field**, in Settings on the phone and in
  the Companion's household and metadata forms, instead of as a message.
- **A Companion in server mode sends no notifications.** Nobody sits at a
  server, so it stays quiet; so does a computer with no screen.

### Fixed

- **The media notification's seek bar shows the song's real length.** It
  took the length from the library, which could be wrong; it now uses the
  length the player measured. The in-app slider also follows a seek made
  from the notification while paused.
- **The remote link works when Android starts playback by itself** (media
  resumption, a Bluetooth button, after an update), without opening the
  app first.

## [5.1.0] - 2026-12-11

5.1 is the Network: the household drawn as a graph, a link that follows
the network as it changes, and a phone the Companion can wake. Plan and
step log: docs/archive/PLAN_5.1_NETWORK.md.

### Added

- **The household as a graph.** The Companion's Network page and the
  phone's Sync → Network draw every device as a node and every link as an
  edge, styled by the path it uses (cable, same Wi-Fi, direct over the
  internet, or through a relay named by its region). Four lenses switch
  what the edges say: Connections, Sync, Music and Activity. Tap or click
  a device for what you can do with it.
- **The Companion can wake the phone.** When you play, search or queue
  songs for a phone that is asleep or away, the Companion sends it a
  small, contentless push and it connects by itself. The push needs
  Google Play services on the phone.
- **The link journal.** The phone and the Companion note every change of
  path (cable pulled, Wi-Fi lost, moved to the relay) with its time, shown
  under Network → Activity.
- **Your music folders, where you look for music.** An empty Companion
  Library offers to add a music folder or drive first and the phone second,
  so a computer or server with no phone can be set up. The Library toolbar
  has Folders…, and Home asks for a folder until the computer has one.

- **Lyrics, on the phone and the Companion.** A LYRICS button beside
  QUALITY shows the song's words in place of the artwork on the phone, and
  in a Lyrics tab of the Companion's Now playing drawer. Timed lyrics
  follow the song: the line being sung is lit and kept in view, and a tap
  on a line plays from there. Lyrics come from LRCLIB the first time a
  song's lyrics are opened. When a Companion is linked it does the lookup
  and the phone does none. They are kept in the library, not in your files,
  and sync to every device like the rest of the catalogue. You can look
  them up again, or type or paste your own (plain or LRC); your own are
  never replaced. The Companion can also fetch lyrics for the whole library
  in one pass, at a polite pace you can stop. Lyrics already in a song's
  tags are shown as they are, without a lookup.

### Changed

- **Transfers and streams ride through a dropped link.** Downloads, sends,
  streams, the DSP offload and computer-to-computer fetches carry on when
  the link moves from cable to Wi-Fi to the relay, instead of failing.
- **The link follows the network at once.** The phone and the Companion
  react to network changes and to the tunnel's own path changes as they
  happen, and poll less, so the radio wakes less often. Bulk transfers on
  the same network stay on plain HTTP, which measured faster.
- **Playing on the Companion survives restarts.** A phone that handed
  playback to the Companion keeps doing so through an app restart, a blip
  in the link or a new Companion tab.
- **A phone goes by its name.** The Companion called the phone's songs
  "on This phone". A phone is now named after the device ("Pixel 8")
  everywhere but on itself, and the Library's summary counts every song,
  those on the phone and those on the computer.
- **The computer draws the Queue Roadmap itself.** The roadmap used to come
  from the phone, so it was missing while the phone was away. The computer
  now builds the acoustic map from the analysis already synced to its
  catalogue, rebuilding only when the analysis changes, and draws the
  roadmap for either player. The short walk preview when you pick a point
  still comes from the phone, when it is linked.
- **Companion: one now-playing place.** Home's now-playing card is gone;
  the mini player at the bottom is where the song is. As on the phone, it
  has AUTO-PLAY, QUALITY and PHONE (or COMPUTER) controls, a word over each
  icon; PHONE opens out to name the device on hover and when it changes,
  and picks where songs play. Up next is a button with how many tracks
  wait, beside the ⋯. The queue drawer no longer repeats the mini player's
  controls. The song's ⋯ holds details, Add to a playlist and Edit tags;
  the queue's ⋯ holds only queue things (save as a playlist, clear).
- **Companion search stays in place.** Home's search field takes typing
  itself and its results drop down under it, without a window over the
  page. ⌘F (or /) puts the cursor in the page's search field; ⌘K is gone.
- **Shuffle and Auto-Play are one switch.** They already turned each other
  off, so they now share one switch with a thumb: tap a side to turn it on
  and the thumb slides there; tap the lit side to go back to the queue in
  order. On the phone it sits where Shuffle and Auto-Play were, with the
  mode named above it (IN ORDER, SHUFFLE or AUTO-PLAY). A fling across it
  also switches, and holding Auto-Play still opens its coverage sheet. In
  the Companion it sits left of the transport, and AUTO-PLAY's old place
  in the mini player is free.
- **Recent searches in the drop-down.** The Search page's Recent searches
  card is gone. Both search fields show recent searches (this computer's
  and the phone's) when opened. While typing, the rest of a matching
  recent search shows faintly after the cursor, and Tab (or →) takes it.
  With the arrows on a suggestion, Tab puts its words in the field. Enter
  searches.
- `acoustic_geometry.dart` moved from the phone app to `mai_an_core`. The
  old import path still works through a re-export.

### Fixed

- **Playback could stay silent after an update.** If the app restarted
  in the middle of playback (an update, or the Companion sending play at
  once) and a play came before Android had given the player its audio
  session, every play failed until the app was fully stopped. The stock
  equalizer it tripped over is now built only on phones older than
  Android 9, the only ones that use it.
- **Another computer's folders aren't this one's.** Settings → Folders and
  drives listed the household's other computers' folders as if they were
  this computer's, where Take out would have dropped them from the
  library. They no longer show there, and can't be scanned or taken out
  from here.
- **Companion Home no longer redraws on every change.** Skipping a song
  updated the whole page, restarting every cover. Home and Listening now
  patch in place: only the parts that changed repaint.
- **The Companion's seek bar shows again.** The native slider's played part
  never drew in the Mac's web view. It is now drawn by the page: a played
  fill that glides, a hover preview of where a click lands, and a knob to
  drag.

## [5.0.0] - 2026-12-10

5.0 is the home server: the phone and any number of computers share one
library as equals, and a computer can run headless as the household's
always-on server. Plan and step log: docs/archive/PLAN_5.0.md.

### Added

- **Linux.** The Companion runs on Linux (x64 and arm64) as well as macOS.
  `install.sh` installs it as a systemd user service that keeps running
  without a login, and updates swap the installed bundle in place. A Docker
  image and a compose example are included. A computer without a display
  runs headless.
- **The page from another device.** A computer's page opens in any browser
  on the network or over the remote link, after signing in with a one-time
  code. On the phone: Companion settings → "Open the computer's page".
- **Households.** Pair as many computers and phones as you like. Each device
  has its own key, so removing one leaves the rest paired. Computers pair
  with each other by address and PIN and sync between themselves, and the
  phone keeps several computers and uses whichever one it reaches.
- **Network replaces Devices.** It shows every device in the household,
  whether it's online, how it's reached and the delay on each link, plus
  what's streaming now and each device's cache use. The phone's Sync screen
  shows the same.
- **Where your music lives** (Settings → How your library works): every
  device keeps everything, the server keeps everything and this device keeps
  what you pick, or each device keeps its own. Computers pass files to each
  other and check every file against its content hash.
- **The last-copy rule.** "Remove from this device" removes a file only
  when another device holds an identical copy. Otherwise it says so.
  **Free up space** removes songs that are safe elsewhere, the longest
  unplayed first, down to a size you choose.
- **Roles.** Each computer is a *Companion* (a full player) or *the server*
  (keeps and sends music but never plays it).
- **Streaming.** A song this device doesn't have plays from a device that
  does, in its original quality, and is kept in a cache of the size you
  choose. "Keep on this device" turns a cached song into a real one. This
  works both ways between the phone and a Companion.
- **Two new buttons in Now playing:** *quality* picks which copy of the
  song plays, and *plays on* picks where the sound comes out. Choosing a
  Companion in plays on hands the queue to it and turns the phone into its
  remote.
- Devices find each other and connect on their own.

### Changed

- "Mac" is now "computer" throughout the app and the page.
- Folders are chosen with a folder browser in the page instead of Finder
  dialogs.
- Cover art is resized with ffmpeg.
- Renames and deletes retry while a drive or network share is busy.
- Received files are checked more strictly so they stay inside their
  folder.
- The phone is built with Flutter 3.44.

### Notes

- Link protocol stays 3: 4.5 phones and computers still connect.
- An iOS player preview is in the source, but there is no iOS download yet.

## [4.5.1] - 2026-12-07

### Security

- **Files from the other device stay inside their folders.** A song's file
  path received through sync could point outside the Mac's music folder
  (`../…`), and the Mac would read it, send it to the phone, or write tags
  into it. A song id from the phone could name a folder outside the
  Mac's outbox, which the Mac then deleted. Both are refused now: such a
  path counts as a missing file, and such an id sends nothing. The Mac's
  "Show in Finder" and outbox clean-up check folders properly, and adding
  a folder no longer slips past the overlap check with `..` or a trailing
  `/.`. Only a paired device could send these, so nothing outside your own
  devices could use them.

## [4.5.0] - 2026-12-07

### Changed

- **4.5 groundwork: the library is songs, not file paths.** The first time
  the app opens after the update it moves the library into a new layout:
  every song once, with its files, plays and playlist entries attached to
  the song. A copy of your library is kept next to it as `library.db.before-4.5`,
  the move happens all at once, and if any count comes out different it is
  undone and the library stays as it was. Removing a file no longer removes
  the song, its plays or its playlist entries; they wait for the file.

- **4.5: one library on every device.** Songs, their tags, artwork,
  playlists, play history, the analysis the Mac made, and what waits in To
  review are the same on the phone and the Mac, and a change made on either
  reaches the other, even if the other was away when you made it. When both
  changed the same thing, the newest edit wins. Only the audio files are per device: a song a device doesn't have
  shows grey and can be downloaded. There is no setting for any of this.
- **4.5: the Mac and the phone share one library.** The Mac now reads and
  writes the same catalogue the phone syncs, instead of a copy the phone
  pushed. Playlists made or changed on the Mac are edited directly there and
  reach the phone at the next sync; a smart playlist, a refill or a longer
  seed walk is still asked of the phone, because only it has the station
  graph. The phone no longer keeps a separate change log for the Mac. The
  link is protocol 3: an older phone or Mac is told to update.
- The phone's own transfer downloads now say which link they speak, as every
  other request does.
- **4.5: a file knows its song.** Files the Mac rewrites from its songs now
  carry the song's id in a tag of their own (`MAIAN_SONG`; every other tag and
  the artwork stay), so a device that finds the file knows which song it is
  without matching tags or audio. A file whose length does not fit the song
  is not trusted.
- **4.5: ask the Mac for a song this phone lacks.** The phone can ask the Mac
  for any song by its id. The Mac copies its best file of it (lossless first,
  then the higher bitrate) with the song's tags and id written in, and sends
  that copy the way it sends any file: resumable, size-checked, removed from
  the Mac's outbox once the phone has it. The Mac's own file is never
  touched. The song's analysis already came with the catalogue, so the phone
  analyses nothing. On a relay or mobile data it says what the download costs
  and asks first.
- **4.5: songs this phone doesn't have show up grey.** The Library now lists
  every song of your catalogue. The ones whose file is on the Mac (or a
  drive) but not on this phone are dimmed, say where they are and how big the
  best copy is, and can be downloaded: one song, a selection, an album, an
  artist or a playlist's missing songs. To list only the songs on this
  phone, untick Show tracks not on this phone in the Songs tab's Sort menu;
  the choice is kept whatever the sort. Playing only ever uses
  songs that are on the phone, and says how many it skipped. A downloaded
  file joins the song it already was, so nothing is added twice and nothing
  is analysed again. Deleting a file from the phone leaves the song in the
  catalogue as a grey row.
- **4.5: the Mac downloads songs from the phone, into "Downloads go here".**
  A song only the phone has can be downloaded to the Mac from the Library
  (one song, a selection or an album; the ones the Mac already has are left
  out). Files land in the folder marked **Downloads go here** in Library →
  Files: your first folder unless you pick another there (with none, a
  `MaiAn` folder in Music). That folder is part of the library, so the file
  is scanned and joins the song it already was, whatever its tags say. It is
  kept exactly as the phone sent it.
- **4.5: Remove from this device, and Delete from library.** A song's menu
  on the phone now has two actions instead of one. **Remove from this
  device** deletes the file to free space and the song stays in your library
  (grey here, with where it is); on the last copy anywhere it says so first.
  **Delete from library** removes the song on every linked device, with its
  plays and its place in playlists, and deletes the file on this phone.
  Files on other devices stay on disk, but those devices stop listing them,
  so the song does not come back on their next scan; a file that is changed
  or replaced afterwards is read again, and Wipe DB starts over from what is
  on disk. The Mac's Library has the same
  two (**Remove from this Mac…**, **Delete from library…**), with the same
  confirmations. Clear Library Index and Wipe DB now say they reach your
  other devices too, because the library is shared.
- **4.5: smaller fixes to the shared library.** The Songs tab remembers
  whether it shows the songs not on this phone. Searching Albums or Artists also finds the ones whose songs are only
  on another device. A song the Mac downloaded while it was already scanning
  that folder joins its song on the next scan, instead of staying a second
  song. On the Mac, comparing the songs two devices found on their own runs
  in the background, so the pages and the link stay responsive during a
  large first sync. A playlist row left behind by a playlist deleted long ago
  no longer stops the update from moving an old phone library.
- **Mac Library: "Recently played" is a sort, not a tab.** The Library
  page's Tracks tab has a **Sort** menu (Recently played, Recently added,
  Title, Artist, Album, Genre, Year, Length, Format, Where it is). Pick the
  active one again to reverse it. The date column follows the sort: when
  each song was last played, or when it was added. Songs never played go
  last. Home's History button and the omnibar open it sorted by recently
  played.
- **Mac Settings: the "phone's settings show when it's connected" notice
  only appears under the Phone filter**, and only with no phone connected.
  Before, it sat above every group, whatever you were looking at.
- **Mac Companion: a Theme setting.** Settings → This Mac → General has
  Auto (follow macOS, as before), Light and Dark. It is kept in the
  browser or window that shows the page, and changes the page at once.
- **Mac player: Auto-Play is a small icon.** The sparkle button in the
  player bar no longer carries a label; hover for what it does.

### Fixed

- **Every update says where it comes from.** The update dialog, the
  notification, the reminder card and Settings now name the version and
  the source: "Mai An 4.5.0 is ready", then "From your Mac · 40 MB" or
  "From GitHub · 40 MB". Before, an update from the Mac said only "App
  update from your Mac", with no version. A new build of the version you
  already run says "New build of Mai An 4.5.0".
- **Pick GitHub or the Mac when both have the update.** When both offer
  the same version, the line says "also on GitHub" and **Use GitHub**
  switches to it (or **Use Mac** back). The Mac's build still comes first
  by default: it's faster and needs no internet.
- **A song with no file on the phone can be deleted from the library.**
  Tap a grey song: **Delete from library** is under Download. Before, only
  a song with a file on the phone could be deleted there.
- **Moving between the cable, Wi-Fi and the remote link no longer looks
  like a lost phone.** The phone opens the new link before it closes the
  old one, so the Mac's pages keep working instead of showing "Could not
  load… Try again" until you tap it.
- **Closing the app no longer stops transfers.** A download from the Mac, a
  send to it, an offload or a backup upload keeps the link up with Mai An
  swiped away, as music playing does, and lets it go when done.

## [4.3.0] - 2026-12-05

### Added

- **Updates from GitHub, no Mac needed.** Settings → Updates on the phone
  shows the newest release from GitHub, with what's new. It checks once a
  day (it can be turned off) and on Check now; nothing downloads until you
  tap Update. On mobile data it says so first. When the Mac offers a build
  too, the newer of the two is offered.
- **A reminder after "Not now".** A card at the top of Settings says an
  update is still waiting; tap it to update, or dismiss it for that
  version.
- **Install the Soulseek engine from the app.** Settings → Updates →
  Install Soulseek engine fetches the engine of this version from GitHub.
  Soulseek's "engine isn't installed" message has an Install button. The
  engine then updates along with the app.
- **The Mac Companion updates itself.** Settings → This Mac → Companion
  updates: the version, Check now, a daily check, what's new and **Update &
  restart**. Home shows when a new Companion is out. The page reloads into
  the new version by itself. A developer build checks but doesn't install.

### Security

- **Every GitHub download is checked twice.** Its SHA-256 must match the
  release's, and before installing, the APK must be the expected app,
  signed with a key of the installed app, and newer than it. Downloads only
  follow GitHub's own hosts over HTTPS. The Mac checks the zip's checksum
  and the version of the app inside before swapping, and keeps the old app
  if the swap fails.

### Changed

- **Device cards without the link rows.** On Devices, the buttons under
  the phone and Mac cards (Health, Updates, Services, Received tracks)
  repeated the tabs right below them. They are gone; click a figure on a
  card instead: battery or storage opens Phone health, the app version
  Updates, Analysis This Mac's settings, the Companion version its updates. A phone
  that isn't connected gets a Connect (or Pair) button in its card.
- **"N off" means something.** The Settings badge in the sidebar counted
  every switch that was off, preferences included, so a fresh install
  always showed "1 off" while the Mac card said "4 of 4 services on". Both
  now count the same four services the phone link needs.
- **To review is in Library.** Matches a scan wasn't sure of and tags
  that disagree were a card in Settings → Library & Files, though they are
  decisions about songs, not settings. They are now Library → To review,
  with a count on the tab; ⌘K finds it as "To review". Settings keeps the
  folders and drives. The phone's own list is fetched only while the tab
  is open.
- **One set of playback controls on Home.** The Now playing card had its
  own Previous, Play and Next above the mini player's identical ones. The
  card now shows the song, its links and what's up next; the mini player,
  with seek, shuffle and repeat, is the one place to control playback.
- Settings no longer shows the phone's settings revision ("rev 12") in its
  toolbar; it says whose settings they are.
- **Every update in one place.** Devices → Updates covered the phone app
  and the engine only; a new Companion was mentioned on Home alone. The
  tab now says when one is out, with a button to its update card, and the
  Mac card shows "v4.2.0 → 4.3.0".
- Tracks waiting to go to a phone on the live link say "Offered on the
  phone" instead of "Next check": the phone was asked at once, nothing
  waits for a check.
- **Companion & Sync on the phone asks the Mac less.** The screen asked
  the Mac for waiting tracks on nearly every change in the connection while
  it was open, yet its count could still be out of date right after the Mac
  sent something. The count now comes from the sync itself, kept by every
  check and by the Mac's own nudges, and the Mac is asked when the screen
  opens and when the link comes up. The separate Check Pending row is gone:
  Download from Mac asks again when nothing is known to wait.
- The Mac's hints now name the phone's buttons as the phone does (Send
  Backup to Mac, Report a Problem).
- With Companion Sync off, its status on the phone says "Off · turn on
  Companion Sync to reach your Mac" instead of "Offline · Inactive".
- Stay reachable's "Turn off after" and battery limits show only once it
  can be turned on (after pairing by QR code), not under a switch that
  can't move.
- The Mac keeps one record per phone. The same phone over Wi-Fi, the
  cable and the remote link made three, each knowing only what that path
  had told it; the record now follows the path the phone last used.

### Fixed

- **Links into Settings land on the right section.** A link such as the
  offline phone's Connect button, or the Companion update links, scrolled
  Settings before the phone's settings had loaded; they then pushed the
  section away, so the page showed Library & Files instead of Sync &
  Remote. It now scrolls once they are in.
- **The transfer dialog no longer outlives the link.** When the Mac
  stopped answering while "Download?" was open, tapping Download said
  "Queued 0 tracks". The dialog now closes with the link, and the tracks
  are offered again once the phone reconnects.
- **Faster answers when the phone switches path.** Moving from Wi-Fi to the
  cable (or back) replaced the live link, but a Companion action sent just
  before waited 15 s for "The phone did not answer". It now fails at once,
  and the phone backs off properly if the Mac keeps closing the link.

- **Stay reachable keeps the phone reachable with the screen off.** It
  held no wake lock, so the phone fell asleep soon after the screen went
  off: it stopped answering the Mac, and the Mac lost control at once. It
  now keeps the phone awake while it's on, within its own limits (the
  timer, the battery floor, Battery Saver).
- **Pausing from the Mac no longer cuts the remote off.** In the
  background the link was kept only while music played, so a pause, from
  the Mac or anywhere, closed it and Play on the Mac had nothing to reach.
  It now stays while the player holds its service (10 minutes after a
  pause, as the notification does).
- **A phone waking from sleep keeps its link.** Two REST pings lost to a
  radio still waking up dropped the whole session, live link included.
  While the live link is up it decides: the session drops after four
  misses, or when the socket itself goes.
- **The remote link starts faster.** A tunnel that had just started was
  given 1.5 s to answer, which it rarely managed, so each try failed and
  waited for the next round. It gets 6 s. Away from the saved network the
  tunnel starts while the Wi-Fi address is still tried, not after.
- **Home again, the phone moves off the remote link.** Connected through
  the tunnel, it stayed there even on the Mac's own Wi-Fi. It now checks
  once a minute whether the Mac answers on the local network (the Mac
  names its addresses over the tunnel) and moves there.
- **The Sync screen says what is going on.** "Searching for Mac on
  network or USB…" showed even when nothing was looking. It now says what
  each path answered ("No answer at 192.168.1.20 · Remote link: connecting"),
  the path being tried before that, and nothing about searching when
  nothing is. The Stay reachable notification says the same.

## [4.2.0] - 2026-12-03

_One search box, VPN-gated Qobuz and Deezer from the Mac, fewer pages,
artwork editing and artist pictures._

Update the phone as well: new Companion features need it, and the Mac
offers Qobuz and Deezer only to a phone with this release. The link
protocol is unchanged, so an older phone still pairs and syncs.

### Security

- **Qobuz and Deezer from the Mac need the phone's VPN.** Search, album and
  artist lookups, previews and downloads that the Mac asks for are refused
  while the phone's VPN is off; an unknown network counts as off. New
  releases use Deezer's free API and are exempt. The phone needs this
  release, and the Mac offers Qobuz and Deezer only to a phone that has it.
- **The Companion page never contacts an outside server.** A strict content
  policy keeps it to this Mac. New-release covers and 30-second previews
  are fetched by the phone and handed over, so the Mac's own address never
  reaches Deezer or Qobuz. Until the phone has this release, new releases
  show placeholders and a note to update the phone.
- **Artist pictures are off until you turn them on.** When on, the phone
  looks artists up on Deezer's free API without a VPN, like new releases,
  sending only the artist's name. While off, the Mac asks the phone nothing.

### Added

- **Change a cover from the tag editor.** The editor shows the current
  cover. Replace it with an image you choose, drop or paste (⌘V), or remove
  it. The Mac resizes the image to 1200 px at most and saves it as JPEG
  before sending it. If the folder has its own cover image, the editor says
  so when you remove one, as the phone then shows the folder's image.
- **Change album artwork.** "Change album artwork…" in a Library row's menu,
  and "Change artwork…" next to the album filter, put one cover on every
  track of the album at once.
- **Find artwork online.** "Find online…" shows covers from MusicBrainz and
  Cover Art Archive (open projects, no VPN needed). While the phone's VPN is
  on, it also shows Qobuz and Deezer covers. The phone fetches every image.
- **Artist pictures on the Mac.** Turn on Settings → Discovery & Metadata →
  Show artist pictures, and most listened artists (Home and Search), ⌘K
  and Deezer or Qobuz artist results show the artist's picture instead of
  a grey icon. The phone's own screens don't change. The phone looks each artist up once on Deezer's free
  API, takes only an exact name match, and keeps the picture. An artist
  with none keeps a round tile with their initial, and is looked up again
  after 30 days. The phone needs this release.
- A changed cover shows straight away everywhere: on the Mac's tiles, in
  the phone's library and in its now-playing notification. The phone needs
  this release for removing and finding covers.

### Changed

- **One search box.** Search looks in your library by default. Qobuz,
  Deezer and Soulseek are picked on the magnifying glass at the left of the
  box, which then takes that source's colour and name. The menu shows
  whether the phone's VPN is on. Leaving Search goes back to the library,
  so an online search never starts by accident. Library results have a
  "Show in Library" button.
- **Library rows work like a Mac list.** A click selects a track and
  highlights it clearly; it no longer brings up the action bar. A double
  click plays, and right-click opens the same menu as ⋯ (for the whole
  selection when the track is part of it). ↑ and ↓ move the selection, and
  ⇧ extends it. The action bar now appears only when two or more tracks are
  selected. Right-click also opens the ⋯ menu on other track tables, such as
  playlists and search results.
- **Go anywhere with ⌘K.** A search field on Home, and ⌘K on any page,
  finds songs, artists, albums, playlists, pages and settings. It only
  looks on this Mac and the phone; its last row opens Search for anything
  online.
- **Fewer pages.** Metadata is now a Library tab, Listening is the last
  section of Home (7 days by default), and Transfers is a Devices tab with
  its count on the tab. Old links (`#metadata`, `#listening`, `#transfers`),
  the number keys and the `g` shortcuts lead to the new places.
- Dropping an APK on the page opens the Updates tab; in 4.1.1 it landed
  on Home.
- **Devices in tabs.** The phone and Mac cards and anything worth a look
  stay at the top. Below them, Phone health, Maintenance, Updates, Reports
  and Activity each have a tab instead of one long scroll. Updates and
  unread reports show a count on their tab, and the last tab is remembered.
  Links such as `#devices/updates` open the right tab. The activity log is
  always shown in its tab instead of folded away.
- **Refresh on the device cards.** The phone's card asks it for a fresh
  health report straight away instead of at its next five-minute turn. The
  phone needs this release; older phones ignore the request. This Mac's
  card reads its disk again.

### Removed

- **Most played in the Library.** The Library keeps Tracks and Recently
  played. Most played is still in Listening, now at the end of Home.

## [4.1.1] - 2026-12-03

_Fixes and polish._

Mac only; the phone and the link are unchanged.

### Changed

- **The player bar is easier to use.** Controls sit in the middle with a
  wider progress bar that shows the time under the pointer. Auto-Play is a
  labelled switch rather than an unlabelled sparkle. The artist and album
  open in the Library. A ⋯ menu holds song details, Start Radio from this
  song, tag editing and Sound.
- **Settings: Phone, Mac and Both.** Both now shows only what the phone
  and this Mac do together (pairing, reaching the Mac away from home,
  transfers, unpairing) instead of everything. Phone and Mac each include
  those shared settings. Click the lit filter again to see every setting.
  The Changed filter is gone.
- **Rebuild from the Updates card.** Devices → Updates → Mai An app has a
  Rebuild button that builds the phone app on this Mac and offers it, with
  a confirmation. Before, it was hidden under Advanced.
- **Stations page removed.** It did what Auto-Play and Start Radio already
  do from the player bar. Number keys moved up one: Jarvis 5, Sound 6,
  Metadata 7 and Listening 8.

### Fixed

- The Jarvis page failed to draw ("null is not an object") and showed
  nothing to type into.
- The icons in Devices → Backup & database had no size and stretched
  across the whole card.
- A track tagged with many genres pushed its row's text across the whole
  Library table. Rows now show the first genre and how many more there are.

## [4.1.0] - 2026-12-03

_Your library from any tool._

Mac only; the phone and the link are unchanged.

### Added

- **Other apps (MCP).** Claude Desktop, Claude Code or any MCP client on
  this Mac can search the library, read a song with its copies, plays and
  history, edit or suggest metadata, undo, and find duplicates and gaps
  (Settings → Library & Files → Other apps, off until you turn it on; the
  card shows the line to paste into each client). One song this Mac holds
  is edited at once, with undo; several songs, or songs the phone holds,
  wait for you in To review. `maian mcp` connects clients that start a
  program.
- **Backups in one step** (Settings → Library & Files → Backup). This
  Mac's library, settings and pairing, plus the phone's newest backup, in
  one folder per backup on any folder or drive: by hand, or daily or
  weekly. Restore… checks the backup and puts it back at the next start,
  keeping what it replaces.
- **Look it up**, on a song's page: links to MusicBrainz, Discogs and a
  lyrics search, and facts fetched from MusicBrainz (recording id, ISRC,
  year, album, track, genre) and lyrics from LRCLIB, beside the song's own
  values. Tick what to use: an edit with undo on a song this Mac holds, a
  suggestion in To review on one the phone holds.

## [4.0.0] - 2026-12-03

_One library, played anywhere._

Major: the phone's database becomes a library of songs (each with its
files), converted once at first start (a backup is kept as
`library.db.before-4.0`). Link protocol unchanged: the new fields are
optional, so a 3.x Mac ignores them and a 4.0 Mac with a 3.x phone just
has no songs.

### Added

- **Songs, not files.** A song holds the metadata; every copy of it (the
  phone's AAC, the Mac's FLAC, one on a drive) is a file of that song, and
  plays, playlists and edits follow the song. Every change is kept in the
  song's history and can be undone.
- **Folders and drives on the Mac** (Settings → Library & Files). Add any
  folder or drive; it's scanned in the background, and its files join the
  songs they belong to by tags and length (and by audio fingerprint when
  Chromaprint is installed). A drive that's unplugged keeps its songs,
  shown greyed. Unsure matches wait in **To review**, never merged
  silently.
- **Tags kept in step.** An edit reaches the tags of every copy, on the
  phone and in Mac folders where you've turned **Write tags** on (off by
  default). Cover art, ReplayGain and other tags the song doesn't hold are
  kept; a file that can't be rewritten safely is left alone. A file changed
  by another program becomes a suggestion in To review.
- **Play on this Mac.** An output picker in the mini-player moves the queue
  between the phone and the Mac. The Mac plays its best copy, converting
  what the browser can't play, and has the phone send songs only the phone
  holds; the EQ, Dynamism and Punch apply as on the phone.
- **Where each song is.** The Library's Where column shows every copy (the
  phone, each folder or drive, the format, lossless, offline), with filters
  (only on this Mac, only on the phone, lossless, tags waiting) and a sort
  by best quality. Songs only the Mac holds appear and play on the Mac.
- **A page per song**: every field, every copy with its technical facts,
  how it's been listened to and why (you, autoplay, a playlist, Jarvis),
  and, for songs this Mac holds, editing and history with undo.
- Plays record who chose the song (you, autoplay, a playlist, Jarvis), and
  plays heard on the Mac count on Listening.

### Changed

- The phone's tag editor and scans go through the song library; the Mac
  keeps its copy of the phone's library in `catalogue.db`.
- MP3 and M4A tag writing no longer drops cover art, ReplayGain or
  MusicBrainz ids.

## [3.3.0] - 2026-12-03

_The Mac Companion redesign._

Link protocol unchanged (the new phone methods are advertised in `can`;
older Macs ignore them).

### Added

- **Home for listening.** The Mac's Home page leads with what's playing
  (large cover, controls, the next four tracks), then shelves: new releases
  from your artists, your playlists, recently added albums, recently played
  tracks and your week in listening. Device status is one line; anything
  that needs a look links to Devices.
- **Listening page.** Time listened per day, week or month over 7, 30, 90
  days or all time, compared with the period before; top artists, albums,
  tracks and genres; how much you play through versus skip; the hours and
  days you listen; and the library's formats, bitrates, lossless share and
  growth. Built from the Mac's copy of the play history, so it works while
  the phone is away.
- **Album covers on the Mac.** Library rows, playlists (four-cover mosaics,
  as on the phone) and Home show covers. The phone sends each cover once
  (`art.covers`), and the Mac keeps them.
- **One Settings page for both devices.** Settings are grouped by what they
  do (Playback & Sound, Library & Files, Downloads & Sources, and so on)
  with a badge for the device each card belongs to, search across every
  row, "Changed" and per-device filters, reset to default, and links that
  land on a row (`#settings/<key>`). The phone's manifest gains `group`,
  `keywords`, `default` and `advanced` per field.
- **Devices page.** The phone's card, this Mac's card, things worth a look,
  phone health, updates and problem reports, in one place.

### Changed

- The Mac's sidebar is grouped by what you do: Listen (Home, Library,
  Search, Playlists, Stations, Jarvis), Shape (Sound, Metadata, Listening),
  Devices (Devices, Transfers), with Settings at the bottom. Old addresses
  (`#phone`, `#updates`, `#reports`, `#overview`) still work.
- Every Mac page follows one layout (title row, toolbar, sections) and one
  set of empty, loading, offline and error states.
- A part of a Mac page that fails to draw now shows a message instead of
  stopping the whole page.
- The Mac keeps up to 2000 covers (about 60 MB) instead of 200.

## [3.2.0] - 2026-12-03

### Added

- **Live-link RPC and remote audit log (link protocol 2).** The Mac Companion
  and phone now speak versioned RPC calls (`call`/`result`/`event`/`cancel`)
  over the live link, with a phone-side method registry advertised in `can`,
  REST blob handles for large payloads, and an audit log on the phone of
  mutating Mac actions. Playback and queue controls use RPC when both sides
  support protocol 2 while staying compatible with 3.1.0 builds.
- **Phone settings from the Mac.** Settings now includes a **Phone** tab
  rendered from the phone's live settings manifest (`settings.manifest` /
  `settings.set`), with inline ⓘ help, validation, optimistic concurrency
  (`baseRev`), write-only secrets (set or clear, never read back), and clear
  reasons for Android-only settings.
- **Audio & DSP control from the Mac (EQ, Dynamism, Punch).** A new **Audio &
  DSP** page (also reachable from the mini-player) controls the phone's 10-band
  equalizer (interactive curve, debounced live sliders, system and custom
  presets), Dynamism enhancement, and Punch transient expander (presets, live
  band meter, and all timing/range/crossover sliders) using the phone's own
  validation rules.
- **Track tag editing & Metadata Workbench from the Mac.** Edit single or
  multi-selected track tags (including cover art upload) from the Mac Library;
  writes go through the phone's tagger with conflict detection so stale edits
  are shown instead of overwritten. A new **Metadata** page brings the artist
  metadata workbench, audit review queue, batch genre/country editing,
  MusicBrainz / Qobuz / AI lookups, and cancellable streamed Sync and AI
  research passes to the Mac.
- **Search, online downloads, and Soulseek from the Mac.** A new **Search**
  page searches the Mac's local library mirror instantaneously and runs
  streamed, cancellable searches against Qobuz, Deezer, and Soulseek on the
  phone. Downloads queue directly into the phone's download queue and appear
  live on the **Transfers** page. Soulseek follows the parity rule: the phone
  enforces its VPN gate and loud foreground notification while the Mac mirrors
  the live connection banner and transfer state.
- **Stations & random walks on the Mac.** Added an explain trace output to the
  phone's station and artist-graph engine (`stations.walk` / `stations.status`)
  returning each step's candidates, affinity/segue scores, reasons, and 2D
  neighborhood graph. A new **Stations** page (also reachable from Library row
  menus) renders the walk path over the artist/genre graph on an interactive
  canvas with steer-away, **Play this walk**, and **Save as playlist**.
- **Library upkeep from the Mac.** **Phone health** now includes a **Library
  upkeep** card powered by phone RPC (`library.status`, `library.rescan`,
  `library.missing` / `library.remove_missing`, `library.duplicates` /
  `library.delete_tracks`, streamed cancellable `library.analyse`, and
  `library.rebuild_graph`) behind the phone's confirmation copy.
- **Jarvis assistant from the Mac.** A new **Jarvis** page connects to the
  phone's `AssistantController` over RPC (`assistant.state`, streamed
  `assistant.send`, live `assistant.subscribe`, `assistant.clear`, and
  `assistant.set_tts`), streaming live tool-call checklists, token drafts,
  clickable option chips, and synced conversation history without exposing API
  keys.
- **Auto-Play, Start Radio and the queue roadmap on the Mac.** The
  mini-player gains ±10 s seek, the Dynamism badge, an Auto-Play switch and
  **Start Radio** from any track. A **Queue Roadmap** shows where Auto-Play
  is heading next, cluster by cluster, as the phone plans it.
- **A richer Library on the Mac.** Genre, year, date added and bitrate
  columns, filters and sorting; **Pull to Mac** copies chosen tracks from the
  phone to this Mac; playlists support multi-select.
- **Search that starts somewhere.** Before you type, Search shows recent
  searches, new releases from your artists, your most played tracks, artists
  and genres, and library counts. Results can be sorted, filtered, narrowed
  to what you don't own yet and downloaded in batches. Online results play a
  30-second preview on the Mac without touching the phone's queue.
- **Soulseek power controls.** Stay online, the wishlist (with its hits),
  share rescans, a files/folders view with format, bitrate, lossless and
  free-slot filters, and cancelling or clearing uploads from Transfers.
- **Phone upkeep from the Mac.** **Phone health** can back the phone up to
  this Mac, start or cancel analysis on the Mac and switch automatic
  analysis, clear the library index, the DSP features or the whole database,
  and clear the artwork and preview caches. Every one asks the phone's own
  confirmation. Away from home, the data-cost question for analysis is asked
  on the Mac.
- **Every phone setting, including config.toml.** Settings → Phone adds the
  haptic intensity pickers, AI **Test connection** and **Load Gemini
  models**, the Jarvis personality presets, and a raw `config.toml` editor
  that warns before the phone would ignore an invalid file.

### Changed

- **Modular Mac Companion UI with shared components.** Split the Companion web
  UI into native ES modules per page (no JS build step) with shared modal
  confirm dialogs, slide-over sheets, sortable data tables, manifest-driven
  forms, and a multiplexed RPC/state event stream. Confirmation dialogs for
  phone actions now fetch their copy from the phone via `ui.confirms` RPC so
  both devices use identical wording.
- **A tidier Companion.** The sidebar is grouped into Listen, Curate & Sound
  and Device & Sync; the mini-player docks to the bottom of the window; form
  controls are dark throughout; typing is no longer interrupted by live
  updates on Audio & DSP and Metadata. Library can delete tracks and clear
  filters, Metadata can separate aliases and dismiss AI reviews, and
  Transfers can cancel the current download and lists Soulseek uploads.

## [3.1.0] - 2026-12-02

### Added

- **The phone reaches the Mac from anywhere.** Once the phone has been
  paired at home, it can sync with the Mac from another network, cellular
  or public Wi-Fi, with no VPN and no router setup. The link is
  end-to-end encrypted, goes straight between the two devices when the
  networks allow, and through a relay when they don't. Companion & Sync
  shows which: "remote, direct · 12 ms" or "remote, relayed · 80 ms". It
  runs only while Mai An is open or playing. "Unpair every phone" on the
  Mac revokes it.

- **Pair by QR code, from anywhere.** On the Mac, **Pair with QR code**
  shows a code that is good for one phone and for five minutes. On the
  phone, Companion & Sync → **Scan QR code** pairs over the internet,
  with no PIN and no shared Wi-Fi. A code is withdrawn after five wrong
  tries. Until a phone has paired, it reaches only the pairing step on
  the Mac, never the Companion itself. The scanner uses the camera
  without Google Play services, and Android asks for camera access only
  when you first scan. The phone's link key is now sealed by Android
  Keystore, and a copy of the app's data on another device can't pose as
  this phone.

- **Stay reachable.** A new Quick Settings tile, **Mai An Remote**,
  keeps the remote link up with Mai An closed, so the Mac's changes reach
  the phone at once. Tap it to turn it on or off; long-press it for
  Companion & Sync, which has the same switch. While it's on, a
  notification says whether the Mac is connected and when it turns off,
  with **Turn off** and **+1 hour**. It turns itself off after an hour
  (or 30 min to 8 h, or never), when Battery Saver comes on, or when the
  battery falls below 15% (or 10–30%, or never). Off is the default, and
  nothing runs then. A build the Mac offers while it's on arrives as an
  **Update ready** notification with **Install**. To save battery, the
  phone stops sending the now-playing position every few seconds while no
  Companion page is open on the Mac, and sends it at once when one opens.

- **Resumable transfers and data-cost notices away from home.** Tracks
  and app updates downloaded from the Mac now resume where they left off
  if the connection drops, instead of starting over. Away from home, over
  a relay or on mobile data, a new setting under Companion & Sync →
  **Heavy jobs away from home** lets you choose whether large transfers,
  updates and Mac analysis **Ask each time** (default, showing the
  estimated size and connection type), run **Always**, or wait **Only on
  home network or USB**.

- **Your own relay.** When the phone and the Mac can't reach each other
  directly, the link goes through a relay, which sees which two devices
  talk and when, but never what they say. n0's public relays stay the
  default. Settings → Remote access on the Mac now takes the address of
  your own `iroh-relay` instead; the Mac checks that it answers before
  switching. The phone learns it from the QR code, at every connection,
  and just before the Mac moves, if it's connected then. With your own
  relay set, neither side uses n0's services at all.

- **Why the phone isn't connected.** When the phone lets go of the link,
  it tells the Mac why: Mai An was closed, Stay reachable turned itself
  off (timer, low battery, Battery Saver), Companion Sync went idle or
  was turned off, or the phone unpaired. The Mac's Overview shows that
  and since when; a phone that vanished without a word shows as lost.
  While the phone is away, the Mac checks its relay once a minute and
  says when it doesn't answer, and it lists what's waiting for the phone
  (tracks with their size, playlist edits, an app update). In Companion &
  Sync, the phone says why it can't reach the Mac (no answer, the relay
  down, no longer paired), when it was last connected, and what waits to
  be sent. A phone connected from away now shows as "Remote · direct ·
  12 ms" on the Mac instead of a Wi-Fi address.

- **Version check between the phone and the Mac.** Each side now tells the
  other which link protocol it speaks. If one is too old for the other,
  they stay paired and the Mac can still send the phone its update, but
  nothing else is exchanged until the old one is updated. The phone shows
  "Paired with …, not syncing" with the reason, and the Mac's Overview
  names the phone that needs updating. 3.0.0 builds count as protocol 1,
  so they keep working with this release.

### Fixed

- **The Mac no longer keeps serving pages that were closed.** Each
  closed or reloaded Companion page left its live-update stream running
  on the Mac, which kept building updates for nobody until the Companion
  restarted. Now a closed page is noticed at once.

- **An update whose install was cut short can be installed again.** If
  Android's install screen closed without an answer (for example, Play
  Protect's "scan this app?" prompt was cancelled), the phone stayed on
  "Installing" with no button, and the Mac had no way to offer the build
  again. Now the phone gives up on a silent install a few seconds after
  you return to the app and offers "Try again". Each new attempt also
  clears out the half-finished one. The Mac's Updates page has
  **Send again**, which offers the same build as if it were new: the
  phone asks once more, even after "Not now". The offer only gains an
  optional field, so the link protocol stays at 1.
- Tests that failed for reasons other than the code: the downloads pill
  test tapped the pill before it had finished animating in; the settings
  search test still expected the group names the app had before the
  settings redesign; an update test raced a real download; and the
  real-library scan test now runs only when asked to
  (`MAIAN_REAL_SCAN=1`).
- `make_app.sh --install` now waits for the old Companion to exit before
  starting the new one. It used to start too soon, find the phone's port
  still taken, and move the phone to 8946.
- **Plugging in the USB cable now takes over from Wi-Fi or a remote
  link.** Fixed an Android loopback bug that caused the app to fail to
  reach its own USB cable bridge and fall back to Wi-Fi or remote.
  Connecting the cable while already synced over Wi-Fi or remote now
  moves the session onto the cable and closes the unused remote tunnel.
- **Plugging the phone in while locked now connects once unlocked.**
  Android ignores the USB accessory switch while the phone is locked; the
  Mac now retries every 15 seconds and says to unlock the phone, so you
  no longer have to unplug and replug.
- **No more false error reports when LAN broadcast is blocked.** On
  cellular or behind a VPN where local-network broadcast isn't allowed,
  the app no longer logs an unhandled socket error or sends a problem
  report to the Mac.

## [3.0.0] - 2026-12-02

The first public release of the rewrite in Dart and Flutter, replacing the
Python (Flet) app.

### Added

- Mai An Companion for the Mac: a page for the phone's library,
  playlists, transfers, health and now playing, with one-line install.
- A USB cable link to the Mac over Android Open Accessory, without USB
  debugging.
- Soulseek as a full client in a separate engine app, only ever online
  behind a VPN.
- A 10-band equaliser, and Punch (experimental).
- Smart playlists, seed walks, and M3U import and export.

[Unreleased]: https://github.com/cmitsakopoulos/Mai-An-Lab/compare/v5.1.0...HEAD
[5.1.0]: https://github.com/cmitsakopoulos/Mai-An-Lab/compare/v5.0.0...v5.1.0
[5.0.0]: https://github.com/cmitsakopoulos/Mai-An-Lab/compare/v4.5.1...v5.0.0
[4.5.1]: https://github.com/cmitsakopoulos/Mai-An-Lab/compare/v4.5.0...v4.5.1
[4.5.0]: https://github.com/cmitsakopoulos/Mai-An-Lab/compare/v4.3.0...v4.5.0
[4.3.0]: https://github.com/cmitsakopoulos/Mai-An-Lab/compare/v4.2.0...v4.3.0
[4.2.0]: https://github.com/cmitsakopoulos/Mai-An-Lab/compare/v4.1.1...v4.2.0
[4.1.1]: https://github.com/cmitsakopoulos/Mai-An-Lab/compare/v4.1.0...v4.1.1
[4.1.0]: https://github.com/cmitsakopoulos/Mai-An-Lab/compare/v4.0.0...v4.1.0
[4.0.0]: https://github.com/cmitsakopoulos/Mai-An-Lab/compare/v3.3.0...v4.0.0
[3.3.0]: https://github.com/cmitsakopoulos/Mai-An-Lab/compare/v3.2.0...v3.3.0
[3.2.0]: https://github.com/cmitsakopoulos/Mai-An-Lab/compare/v3.1.0...v3.2.0
[3.1.0]: https://github.com/cmitsakopoulos/Mai-An-Lab/compare/v3.0.0...v3.1.0
[3.0.0]: https://github.com/cmitsakopoulos/Mai-An-Lab/releases/tag/v3.0.0

export 'ui_script.dart';
export 'ui_style.dart';

/// The control page: a sidebar app over the companion's JSON API. No build
/// step and no network assets; its styles and script are served from
/// ui_style.dart and ui_script.dart. Everything from the phone (names,
/// titles, file names) goes in with textContent, never as HTML.
const uiHtml = r'''<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="dark light">
<title>Mai An Companion</title>
<link rel="icon" href="data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 64 64'%3E%3Crect width='64' height='64' rx='15' fill='%23FFD60A'/%3E%3Cg fill='%23111'%3E%3Crect x='13' y='26' width='6' height='12' rx='3'/%3E%3Crect x='23' y='18' width='6' height='28' rx='3'/%3E%3Crect x='33' y='12' width='6' height='40' rx='3'/%3E%3Crect x='43' y='22' width='6' height='20' rx='3'/%3E%3C/g%3E%3C/svg%3E">
<link rel="stylesheet" href="/app.css">
</head>
<body data-page="home">
<div class="app">
  <header class="topbar" id="topbar">
    <div class="top-left">
      <a href="#home" class="logo" title="Mai An Companion — Home" aria-label="Mai An Home"><svg width="18" height="18" viewBox="0 0 24 24" fill="#111"><rect x="3" y="9.5" width="3" height="5" rx="1.5"/><rect x="8" y="6" width="3" height="12" rx="1.5"/><rect x="13" y="3" width="3" height="18" rx="1.5"/><rect x="18" y="7.5" width="3" height="9" rx="1.5"/></svg></a>
      <h1 class="top-title ell" id="pageTitle">Home</h1>
      <button class="who" id="who" type="button" aria-haspopup="menu" aria-expanded="false" title="Connected devices"><span class="who-trans off" id="whoTrans" aria-hidden="true"></span><span class="dot" id="whoDot"></span><div class="ell"><div class="t ell" id="whoName">Connecting…</div><div class="s ell" id="whoSub"></div></div><span class="who-bat" id="whoBat" hidden></span><span class="count acc who-more" id="whoMore"></span></button>
    </div>
    <nav class="menu top-nav" id="menu" aria-label="Main navigation">
      <a href="#home" data-page="home" title="Home (1 or g h)" aria-label="Home"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M3 10.5 12 3l9 7.5V20a1 1 0 0 1-1 1h-5v-6h-6v6H4a1 1 0 0 1-1-1z"/></svg><span class="l">Home</span><span class="count" id="cHome"></span></a>
      <a href="#library" data-page="library" title="Library (2 or g l)" aria-label="Library"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M4 4v16M8.5 4v16"/><path d="m13 4.5 4.5 15.2M17 4l4.3 15.5"/></svg><span class="l">Library</span><span class="count" id="cLibrary"></span></a>
      <a href="#hub" data-page="hub" title="Hub (g b)" aria-label="Hub"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M21 11.5a8.4 8.4 0 0 1-9 8.4 9 9 0 0 1-3.9-.9L3 20.5l1.5-4.6A8.4 8.4 0 0 1 3 11.5 8.5 8.5 0 0 1 12 3a8.5 8.5 0 0 1 9 8.5z"/></svg><span class="l">Hub</span><span class="count" id="cTogether"></span></a>
      <a href="#tools" data-page="tools" title="Tools (3 or g m)" aria-label="Tools"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M14.7 6.3a1 1 0 0 0 0 1.4l1.6 1.6a1 1 0 0 0 1.4 0l3.77-3.77a6 6 0 0 1-7.94 7.94l-6.91 6.91a2.12 2.12 0 0 1-3-3l6.91-6.91a6 6 0 0 1 7.94-7.94l-3.76 3.76z"/></svg><span class="l">Tools</span><span class="count" id="cTools"></span></a>
      <a href="#audio" data-page="audio" title="Sound (6 or g a)" aria-label="Sound"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M4 21v-7M4 10V3M12 21v-9M12 8V3M20 21v-5M20 12V3M1 14h6M9 8h6M17 16h6"/></svg><span class="l">Sound</span><span class="count" id="cAudio"></span></a>
      <a href="#devices" data-page="devices" title="Network (9 or g n)" aria-label="Network"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="9" y="2.5" width="6" height="5" rx="1.5"/><rect x="2.5" y="16.5" width="6" height="5" rx="1.5"/><rect x="15.5" y="16.5" width="6" height="5" rx="1.5"/><path d="M12 7.5v4.5M5.5 16.5V14a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v2.5"/></svg><span class="l">Network</span><span class="count" id="cDevices"></span></a>
      <span class="nav-sep" aria-hidden="true"></span>
      <a href="#settings" data-page="settings" class="top-gear" title="Settings (, or g ,)" aria-label="Settings"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="3"/><path d="M19.4 15a1.65 1.65 0 0 0 .33 1.82l.06.06a2 2 0 1 1-2.83 2.83l-.06-.06a1.65 1.65 0 0 0-1.82-.33 1.65 1.65 0 0 0-1 1.51V21a2 2 0 1 1-4 0v-.09a1.65 1.65 0 0 0-1-1.51 1.65 1.65 0 0 0-1.82.33l-.06.06a2 2 0 1 1-2.83-2.83l.06-.06a1.65 1.65 0 0 0 .33-1.82 1.65 1.65 0 0 0-1.51-1H3a2 2 0 1 1 0-4h.09a1.65 1.65 0 0 0 1.51-1 1.65 1.65 0 0 0-.33-1.82l-.06-.06a2 2 0 1 1 2.83-2.83l.06.06a1.65 1.65 0 0 0 1.82.33h.01a1.65 1.65 0 0 0 1-1.51V3a2 2 0 1 1 4 0v.09a1.65 1.65 0 0 0 1 1.51h.01a1.65 1.65 0 0 0 1.82-.33l.06-.06a2 2 0 1 1 2.83 2.83l-.06.06a1.65 1.65 0 0 0-.33 1.82v.01a1.65 1.65 0 0 0 1.51 1H21a2 2 0 1 1 0 4h-.09a1.65 1.65 0 0 0-1.51 1z"/></svg><span class="l">Settings</span><span class="count" id="cSettings"></span></a>
      <button class="nav-power" id="powerBtn" type="button" aria-haspopup="menu" aria-expanded="false" title="Power &amp; modes" aria-label="Power and companion modes"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 2v10"/><path d="M18.36 6.64a9 9 0 1 1-12.73 0"/></svg><svg class="caret" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round"><path d="m6 9 6 6 6-6"/></svg></button>
    </nav>
  </header>

  <main class="content">

  <!-- ── Home (overview + unified Search & Downloads row) ── -->
  <section class="page" data-page="home">
    <div class="lib-bar toolbar home-search-bar" id="homeSearchBar">
      <div class="sbox" id="searchBox" data-src="local">
        <button class="sbox-src" id="searchSrc" type="button" aria-haspopup="menu" aria-expanded="false" title="Where to search"></button>
        <input type="search" id="searchQ" placeholder="Search your library, or jump to a page or setting…" aria-label="Search your library, or jump to a page or setting (Command F)" autocomplete="off" spellcheck="false">
        <kbd id="searchKbd">⌘F</kbd>
        <div class="omni-drop omni-list" id="omniList" role="listbox" hidden></div>
        <div class="omni-drop omni-list sug-drop" id="searchSug" role="listbox" hidden></div>
      </div>
      <select class="dsp-select" id="searchLandingType" hidden aria-label="Result type">
        <option value="all">All types</option><option value="track">Tracks</option><option value="album">Albums</option><option value="artist">Artists</option>
      </select>
      <select class="dsp-select" id="searchQuality" hidden aria-label="Download quality">
        <option value="mp3">MP3 320</option>
        <option value="cd" selected>FLAC CD</option>
        <option value="hires">Hi-Res</option>
      </select>
      <button class="primary" id="searchGo" hidden>Search</button>
      <button class="ghost slsk-status" id="slskStatusBtn" type="button" hidden title="Soulseek status and controls"><span class="dot" id="slskStatusDot"></span><span id="slskStatusText">Soulseek</span></button>
      <button class="ghost dl-row-btn" id="homeDownloadsBtn" type="button" hidden title="Downloads"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 3v12m0 0-4-4m4 4 4-4M4 17v2a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-2"/></svg><span id="homeDlLabel">Downloads</span><span class="count" id="homeDlBadge"></span></button>
      <div class="right row" id="searchActions" hidden style="gap:8px;margin-left:auto">
        <button class="ghost" id="searchFilters" aria-expanded="false" aria-controls="searchRefine">Filters <span class="count acc" id="searchFilterCount"></span></button>
        <button class="ghost icon" id="searchSettings" title="Search settings" aria-label="Search settings"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><path d="M4 21v-7M4 10V3M12 21v-9M12 8V3M20 21v-5M20 12V3M1 14h6M9 8h6M17 16h6"/></svg></button>
      </div>
    </div>
    <div id="searchViewBar" class="lib-bar" hidden>
      <div class="seg" id="searchMediaType" aria-label="Result type"><button data-v="all">All</button><button data-v="track">Tracks</button><button data-v="album">Albums</button><button data-v="artist">Artists</button></div>
      <div class="seg" id="slskView" hidden aria-label="Soulseek view"><button data-v="folders">Folders</button><button data-v="files">Tracks</button></div>
      <button class="ghost small" id="searchSelect" hidden>Select</button>
    </div>
    <div id="searchHidden" class="lib-bar small mute" hidden></div>
    <div class="lib-bar card" id="searchRefine" hidden>
      <select class="dsp-select" id="searchSort" aria-label="Sort results"></select>
      <input type="search" id="searchFilter" placeholder="Filter these results" aria-label="Filter these results" style="max-width:220px">
      <label class="row small" id="searchOwnedWrap" style="gap:8px;cursor:pointer"><span class="switch"><input type="checkbox" id="searchHideOwned"><span></span></span>Hide owned</label>
      <select class="dsp-select" id="slskFormat" hidden aria-label="Format">
        <option value="">Any format</option>
        <option value="flac">FLAC</option>
        <option value="alac">ALAC / WAV</option>
        <option value="mp3">MP3</option>
        <option value="aac">AAC / M4A</option>
        <option value="ogg">OGG / Opus</option>
      </select>
      <select class="dsp-select" id="slskMinBr" hidden aria-label="Minimum bitrate">
        <option value="0">Any bitrate</option>
        <option value="192">192 kbps +</option>
        <option value="256">256 kbps +</option>
        <option value="320">320 kbps +</option>
      </select>
      <label class="row small" id="slskLosslessWrap" hidden style="gap:8px;cursor:pointer"><span class="switch"><input type="checkbox" id="slskLossless"><span></span></span>Lossless only</label>
      <label class="row small" id="slskFreeWrap" hidden style="gap:8px;cursor:pointer"><span class="switch"><input type="checkbox" id="slskFree"><span></span></span>Free slot only</label>
      <span class="grow"></span>
      <button class="ghost small" id="searchRefineClear" hidden>Clear filters</button>
    </div>
    <div id="searchProgress" class="stack" aria-label="Search progress" hidden></div>
    <div id="searchBody" hidden></div>
    <div id="searchSelection" class="selbar" aria-label="Search selection" hidden></div>
    <div id="homeShelves">
      <div class="card" id="notifCard" hidden></div>
      <div class="hero" id="hero" hidden></div>
      <div class="card" id="foldersCard" hidden style="margin-top:16px"></div>
      <div class="card" id="nowCard" hidden style="margin-top:16px"><div class="head"><div class="ico acc"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M3 12h3l3-7 4 14 3-7h5"/></svg></div><h2>Right now</h2></div><div id="now"></div></div>
      <section class="sec" id="sec-releases" hidden></section>
      <section class="sec" id="sec-mine" hidden></section>
      <section class="sec" id="sec-added" hidden></section>
      <section class="sec" id="sec-played" hidden></section>
      <section class="sec" id="sec-listening" hidden>
        <div class="sec-head"><div><h2>Listening</h2><p id="lsSub">What you’ve played on your phone.</p></div><div class="right" id="lsRange"></div></div>
        <div id="lsBody"></div>
      </section>
    </div>
  </section>


  <!-- ── Network (5.0 C2 / 5.2 node-first): household topology + inline node/link inspector ── -->
  <section class="page" data-page="devices" hidden>
    <div class="net-workspace" id="netWorkspace">
      <div class="card net" id="netMap" aria-label="The household"></div>
      <aside class="card net-ins" id="nodeInspector" aria-label="Selected device or link"></aside>
    </div>
    <div class="sec" id="sec-attention" hidden>
      <div class="sec-head"><div><h2>Worth a look</h2><p>Warnings from the phone and this computer.</p></div><div class="right"></div></div>
      <div class="card"><div class="list" id="attention"></div></div>
    </div>
    <div id="netDock" hidden>
      <div id="phoneHealthHost" class="stack">
        <div class="row between small" style="gap:8px;flex-wrap:wrap"><span class="mute" id="phoneSub">Battery, storage and library</span><div class="right row" id="phoneHeadRight" style="gap:6px"></div></div>
        <div id="phoneEmpty"></div>
        <div id="phoneBody">
          <div class="grid g2" id="phoneTiles"></div>
          <div class="sub-head">Library</div>
          <div class="stack" style="gap:10px">
            <div class="card flat"><div class="head"><h2>In the library</h2><div class="right"><span class="sub" id="libAt"></span></div></div><div class="grid libtiles" id="libTiles"></div></div>
            <div class="card flat"><div class="head"><h2>Formats</h2><div class="right"><span class="sub">tracks per file type</span></div></div><div id="formats"></div></div>
          </div>
          <div class="sub-head row between"><span>Over time</span><div class="seg" id="range"><button data-d="7">7 days</button><button data-d="30" class="on">30 days</button><button data-d="90">90 days</button></div></div>
          <div class="stack" style="gap:10px">
            <div class="card flat"><div class="head"><h2>Tracks</h2><div class="right"><span class="sub">library size</span></div></div><div class="chart" id="chTracks"></div></div>
            <div class="card flat"><div class="head"><h2>Free storage</h2><div class="right"><span class="sub">on the phone</span></div></div><div class="chart" id="chFree"></div></div>
            <div class="card flat"><div class="head"><h2>Battery</h2><div class="right"><span class="sub">at each report</span></div></div><div class="chart" id="chBattery"></div></div>
          </div>
        </div>
      </div>
      <div id="phoneMaintHost" class="stack">
        <div class="card flat" id="upkeepCard">
          <div class="head"><div class="ico acc"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m15 12-8.5 8.5a2.1 2.1 0 0 1-3-3L12 9"/><path d="M17.6 6.4 20 4l-2-2-2.4 2.4"/><path d="m11 7 6 6 3-3-6-6z"/></svg></div><div><h2>Library upkeep</h2><div class="sub">Rescan folders, clean missing files, review duplicates, and run acoustic analysis on the phone.</div></div><div class="right" id="upkeepRight"></div></div>
          <div id="upkeepBody"></div>
        </div>
        <div class="card flat" id="sec-care">
          <div class="head"><div class="ico blue"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><ellipse cx="12" cy="5" rx="8" ry="3"/><path d="M4 5v14c0 1.7 3.6 3 8 3s8-1.3 8-3V5"/><path d="M4 12c0 1.7 3.6 3 8 3s8-1.3 8-3"/></svg></div><div><h2>Backup &amp; database</h2><div class="sub">Back up the phone to this computer, and clear its database tables and caches.</div></div><div class="right" id="careRight"></div></div>
          <div id="careBody"></div>
        </div>
      </div>
      <div class="card flat" id="macOffloadCard">
        <div class="head"><div class="ico warn"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><path d="M3 12h3l3-7 4 14 3-7h5"/></svg></div><h2>Analysis on this computer</h2><div class="right" id="offRight"></div></div>
        <div id="offBody"></div>
      </div>
    </div>
    <div class="dev-tabs toolbar" id="devTabs" role="tablist" aria-label="Network">
      <button role="tab" data-tab="transfers" aria-selected="false">Transfers<span class="count" id="tabTx"></span></button>
      <button role="tab" data-tab="updates" aria-selected="false">Updates<span class="count" id="tabUpd"></span></button>
      <button role="tab" data-tab="diagnostics" aria-selected="false">Diagnostics<span class="count" id="tabDiag"></span></button>
    </div>
    <div class="dev-panel" data-tab="updates" role="tabpanel" hidden>
    <div class="sec" id="sec-updates">
      <div class="sec-head"><div><h2>Updates</h2><p>New builds of the phone app and the Soulseek engine, offered to the phone. It asks before installing.</p></div><div class="right"></div></div>
    <div id="cuNote"></div>
    <div class="grid g2">
      <div class="card"><div class="head"><div class="ico acc"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="6" y="2.5" width="12" height="19" rx="3"/><path d="M11 18.5h2"/></svg></div><h2>Mai An app</h2><div class="right" id="updRight"></div></div>
        <div id="updBody"></div>
        <div id="offerNotesBox" hidden style="margin-top:12px"><div class="row between"><span class="small strong">What's new in this build</span><span class="tiny mute" id="offerNotesState"></span></div><textarea id="offerNotes" placeholder="Nothing written: the phone shows no notes" style="margin-top:6px"></textarea></div>
      </div>
      <div class="card"><div class="head"><div class="ico violet"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3a14 14 0 0 1 0 18M12 3a14 14 0 0 0 0 18"/></svg></div><h2>Soulseek engine</h2><div class="right" id="engRight"></div></div>
        <div id="engBody"></div>
      </div>
    </div>
    <div class="card" style="margin-top:16px"><div class="head"><h2>History</h2><div class="right"><span class="sub">every build offered</span></div></div><div class="list timeline" id="updHistory"></div></div>
    <details class="adv" id="updAdv">
      <summary><span class="chev"></span><b>Advanced</b><span class="mute"> · build the app here, build folders, offer an APK by hand</span></summary>
    <div class="card" id="buildCard">
      <div class="head"><div class="ico blue"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m15 12-8.5 8.5a2.1 2.1 0 0 1-3-3L12 9"/><path d="M17.6 6.4 20 4l-2-2-2.4 2.4"/><path d="m11 7 6 6 3-3-6-6z"/></svg></div><h2>Build the phone app</h2><div class="right" id="buildRight"></div></div>
      <div class="row" style="align-items:flex-start"><div class="grow"><div class="small strong ell" id="buildProj"></div><div class="tiny mute mono ell" id="buildPath"></div></div><button class="ghost" id="buildPick">Change…</button></div>
      <div class="btns" style="margin:12px 0 4px;gap:18px">
        <label class="row small" style="gap:8px;cursor:pointer" title="Only the code every recent phone runs: the download is under half the size"><span class="switch"><input type="checkbox" id="optArm"><span></span></span>64-bit ARM only (smaller)</label>
        <label class="row small" style="gap:8px;cursor:pointer" title="Raise the +N build number in pubspec.yaml first"><span class="switch"><input type="checkbox" id="optBump"><span></span></span>Raise build number</label>
        <label class="row small" style="gap:8px;cursor:pointer" title="Build the phone's link library (Rust, maian_p2p) first when its source changed"><span class="switch"><input type="checkbox" id="optRust"><span></span></span>Rebuild link library if changed<span class="muted" id="rustStale"></span></label>
      </div>
      <div style="margin-top:12px"><div class="row between"><span class="small strong">What's new <span class="tiny mute" style="font-weight:400">· shown on the phone with the next build</span></span><button class="ghost" id="gitNotes">From git</button></div>
        <textarea id="draftNotes" placeholder="- Fixed the queue jumping when…" style="margin-top:6px"></textarea></div>
      <div id="buildRun" hidden style="margin-top:12px"><div class="bar" id="buildBar"><i></i></div><div class="row between small" style="margin-top:8px"><span id="buildText" class="ell"></span><button class="ghost danger" id="buildCancel">Cancel</button></div></div>
      <div id="buildResult" style="margin-top:10px"></div>
      <div class="btns" style="margin-top:12px" id="buildBtns"><button class="primary" id="buildGo">Build &amp; offer to phone</button><span class="tiny mute" id="buildHint"></span></div>
      <details style="margin-top:12px" id="buildOut"><summary class="small mute" style="cursor:pointer">Build output</summary><div class="log" id="buildLog" style="margin-top:8px;background:var(--card2);border-radius:10px;padding:8px 10px;max-height:240px"></div></details>
    </div>
      <div class="card" style="margin-top:16px"><div class="head"><h2>Offer builds automatically</h2><div class="right"><label class="switch"><input type="checkbox" id="auto"><span></span></label></div></div>
        <div class="opt"><div class="grow"><div class="t">App build folder</div><div class="x ell" id="watchText"></div></div><button class="ghost" id="watchPick">Folder…</button></div>
        <div class="opt"><div class="grow"><div class="t">Engine build folder</div><div class="x ell" id="engWatchText"></div></div><button class="ghost" id="engWatchPick">Folder…</button></div>
        <div class="drop" id="apkDrop" style="margin-top:10px;padding:16px"><b>Drop an APK</b> or <b>choose one</b> to offer it now</div>
      </div>
    </details>
    </div>
    </div>
    <div class="dev-panel" data-tab="diagnostics" role="tabpanel" hidden>
    <div class="sec" id="sec-diagnostics">
      <div class="sec-head"><div><h2>Diagnostics</h2><p>Problem reports from the phone, connection history, and the live link log.</p></div><div class="right"></div></div>
      <div class="card" id="repCard"><div class="head"><h2>Problem reports</h2><div class="right"><span id="repRight"></span></div></div><div class="list" id="reports"></div></div>
      <div class="card" id="connCard" style="margin-top:16px"><div class="head"><div class="ico blue"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M10 13a5 5 0 0 0 7.5.5l3-3a5 5 0 0 0-7-7l-1.7 1.7"/><path d="M14 11a5 5 0 0 0-7.5-.5l-3 3a5 5 0 0 0 7 7l1.7-1.7"/></svg></div><h2>Connections</h2><div class="right"><span class="sub" id="connWeek"></span></div></div><div id="sessions"></div></div>
      <div class="card" id="logCard" style="margin-top:16px"><div class="head"><h2>Link &amp; activity log</h2><div class="right"><select id="logType" aria-label="Which kind"><option value="all">Everything</option><option value="app">Activity</option><option value="link">Link logs</option></select><select id="logDev" aria-label="Which device"><option value="all">All devices</option></select><button class="ghost" id="logCopy">Copy</button><button class="ghost" id="logClear">Clear</button></div></div><div class="log" id="log"></div></div>
    </div>
    </div>
    <div class="dev-panel" data-tab="transfers" role="tabpanel">
    <div class="sec" id="sec-transfers">
      <div class="sec-head"><div><h2>Transfers</h2><p>Music between this computer and the phone. Drop tracks anywhere on this page to send them.</p></div><div class="right"></div></div>
    <div class="grid g2">
      <div class="card">
        <div class="head"><div class="ico blue"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M22 2 11 13"/><path d="M22 2 15 22l-4-9-9-4z"/></svg></div><h2>Send to the phone</h2></div>
        <div class="row between" style="flex-wrap:wrap;margin-bottom:12px">
          <div class="seg" id="quality"><button data-q="original">Original</button><button data-q="aac_256k">AAC 256</button><button data-q="aac_vbr_max">AAC best</button></div>
          <label class="row small" style="gap:8px;cursor:pointer">Analyse first <span class="switch"><input type="checkbox" id="dsp" checked><span></span></span></label>
        </div>
        <div class="drop" id="drop"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M9 18V5l12-2v13"/><circle cx="6" cy="18" r="3"/><circle cx="18" cy="16" r="3"/></svg>
          <b>Drop tracks here</b> or <b>choose files</b><div class="tiny" style="margin-top:4px">FLAC, MP3, AAC, WAV, AIFF, Ogg, Opus</div></div>
      </div>
      <div class="card">
        <div class="head"><div class="ico violet"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/></svg></div><h2>From the phone</h2>
          <div class="right"><button class="ghost" id="changeDir">Change…</button><button id="openFolder">Open folder</button></div></div>
        <div class="small mute">Tracks the phone sends land in</div>
        <div class="mono ell" id="recvDir" style="margin:4px 0 12px"></div>
        <div class="notice"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><circle cx="12" cy="12" r="9"/><path d="M12 11v5M12 8h.01"/></svg><div class="grow">On the phone, long-press a track or album → <b style="display:inline">Send to the computer</b>. Artist and album folders are made for you.</div></div>
      </div>
    </div>
    <div class="card" style="margin-top:16px"><div class="head"><h2>In progress</h2><div class="right" id="queueRight"></div></div><div id="moving"></div></div>
    <div class="card" style="margin-top:16px"><div class="head"><h2>History</h2><div class="right"><div class="seg" id="histTabs"><button data-h="sent" class="on">Sent</button><button data-h="received">Received</button><button data-h="backups">Backups</button></div></div></div><div id="history"></div></div>
    </div>
    </div>
  </section>

  <!-- ── Library: the catalogue, browsed and acted on ── -->
  <section class="page" data-page="library" hidden>
    <div class="page-bar"><p class="page-sub ell" id="libSub">Your songs, on the phone and on this computer.</p>
      <div class="right"><div class="seg" id="libTabs"><button data-v="overview" class="on">Overview</button><button data-v="tracks">Tracks</button><button data-v="albums">Albums</button><button data-v="artists">Artists</button><button data-v="genres">Genres</button><button data-v="playlists">Playlists<span class="count" id="tabPlaylists"></span></button></div></div></div>
    <div id="libEmpty"></div>
    <div id="libOverview" class="lib-stage">
      <div class="lib-bar toolbar">
        <span class="small mute ell">Browse collections or jump straight to tracks, genres, albums, artists, or playlists.</span>
        <span class="grow"></span>
        <button class="pill on" id="libOvSort" aria-haspopup="listbox"></button>
      </div>
      <div class="lib-hero-grid" id="libOvGrid"></div>
    </div>
    <div id="libBrowser" class="lib-stage" hidden>
      <div class="lib-bar toolbar">
        <input type="search" id="libGroupQ" placeholder="Filter albums, artists or genres">
        <button class="pill on" id="libGroupSort" aria-haspopup="listbox"></button>
        <span class="grow"></span>
        <span class="small mute num" id="libGroupCount"></span>
      </div>
      <div class="lib-grid" id="libGrid"></div>
    </div>
    <div id="libMain" class="lib-stage" hidden><div id="libFetch"></div>
      <div class="lib-bar toolbar">
        <button class="pill" id="libBackBtn" hidden></button>
        <input type="search" id="libQ" placeholder="Search title, artist, album or file">
        <button class="pill" id="libArtist" aria-haspopup="listbox"></button>
        <button class="pill" id="libAlbum" aria-haspopup="listbox"></button>
        <button class="ghost small" id="libArtwork" hidden title="Change this album’s cover on the phone">Change artwork…</button>
        <button class="pill" id="libGenre" aria-haspopup="listbox"></button>
        <button class="pill" id="libWhere" aria-haspopup="listbox"></button>
        <button class="pill on" id="libSort" aria-haspopup="listbox" title="Sort the table"></button>
        <button class="ghost small" id="libClear" hidden>Clear filters</button>
        <span class="grow"></span>
        <span class="small mute num" id="libCount"></span>
      </div>
      <div class="card lib-card"><table class="tracks lib" id="libTable"></table><div id="libMore"></div></div>
    </div>
    <div id="libPlaylists" class="lib-stage" hidden>
      <div class="lib-bar toolbar">
        <button class="pill" id="plBackGrid" hidden><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><path d="M15 18l-6-6 6-6"/></svg>All playlists</button>
        <span class="small mute ell" id="plSub">The phone's playlists. Edits made here apply on the phone the next time it checks in.</span>
        <span class="grow"></span>
        <button class="primary" id="plNew"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"><path d="M12 5v14M5 12h14"/></svg>New playlist</button>
      </div>
      <div id="plBanners" class="stack" style="margin-bottom:14px"></div>
      <div id="plEmpty"></div>
      <div id="plTilesWrap">
        <div class="lib-bar toolbar">
          <input type="search" id="plTileQ" placeholder="Filter playlists">
          <button class="pill on" id="plTileSort" aria-haspopup="listbox"></button>
          <span class="grow"></span>
          <span class="small mute num" id="plTileCount"></span>
        </div>
        <div class="lib-grid" id="plGrid"></div>
      </div>
      <div class="pl" id="plMain" hidden>
        <div class="card" id="plDetail"></div>
      </div>
    </div>
    <div class="selbar" id="selbar" aria-live="polite">
      <b id="selN"></b>
      <button class="primary" id="selPlay" title="Play the selection on the phone, replacing the queue"><svg viewBox="0 0 24 24" fill="currentColor"><path d="M7 4.5v15l12.5-7.5z"/></svg>Play</button>
      <button id="selNext">Play next</button>
      <button id="selLast">Add to queue</button>
      <button id="selPl" aria-haspopup="listbox">Add to playlist…</button>
      <button id="selTags" title="Edit tags on the phone">Edit tags…</button>
      <button id="selPull" title="Download the selected songs this computer does not have from the phone">Download to the computer</button>
      <button class="danger" id="selDel" title="Delete selected tracks from the phone">Delete…</button>
      <button class="ghost icon" id="selX" title="Clear the selection (Esc)" aria-label="Clear the selection"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><path d="M6 6l12 12M18 6 6 18"/></svg></button>
    </div>
  </section>

  <!-- ── Downloads (5.2.2 C6: live queue + household history) ── -->
  <section class="page" data-page="downloads" hidden>
    <div class="page-bar end-only"><div class="right" id="dlActions"></div></div>
    <div id="dlBody"></div>
  </section>

  <!-- ── Hub (5.3): friends' chats, playing now, Jarvis, the household; Friends and Party are its own pages ── -->
  <section class="page" data-page="hub" hidden>
    <div class="page-bar"><button class="ghost" id="hubBack" hidden>‹ Hub</button><p class="page-sub ell" id="hubSub">Chats with friends, what they're playing, and your household. Song names only: music never leaves your household.</p></div>
    <div class="hub-home" id="hubHome"><div class="card net ng-card" id="hubNet"></div><div class="tg-side" id="hubSide"></div></div>
    <div class="tg" id="hubChats" hidden><div class="tg-side" id="tgSide"></div><div class="tg-pane" id="tgPane"></div></div>
    <div class="hub-view" id="hubFriends" hidden>
      <div class="card">
        <div class="head"><div><h2>Friends</h2><div class="sub">Other households you share song names and playlists with. Music never leaves your household.</div></div><div class="right" id="friRight"></div></div><div id="friBody"></div>
      </div>
    </div>
    <div class="hub-view" id="hubParty" hidden>
      <div class="card">
        <div class="head"><div><h2>Party</h2><div class="sub">Guests in the room add songs to the queue here from their phones. No app needed, and no music leaves this computer.</div></div><div class="right" id="partyRight"></div></div><div id="partyBody"></div>
      </div>
    </div>
  </section>

  <!-- ── Tools: Metadata Studio, To review, and Jarvis ── -->
  <section class="page" data-page="tools" hidden>
    <div class="page-bar">
      <p class="page-sub ell" id="toolsSub">Metadata workbench, review queue, and Jarvis assistant.</p>
      <div class="right"><div class="seg" id="toolsTabs"><button data-tv="metadata" class="on">Metadata</button><button data-tv="review">To review<span class="count" id="tabReview"></span></button><button data-tv="jarvis">Jarvis</button></div></div>
    </div>
    <div id="libMeta">
      <div class="lib-bar toolbar">
        <div class="seg" id="metaViews"><button data-mv="tracks" class="on">Albums &amp; Tracks</button><button data-mv="lyrics">Lyrics</button><button data-mv="artists">Artists</button></div>
        <div class="meta-kpis" id="metaKpis"></div>
        <span class="grow"></span>
        <div class="row" id="metaHeadRight" style="gap:8px;flex-wrap:wrap"></div>
      </div>
      <div id="metaBody"></div>
    </div>
    <div id="libReview" hidden>
      <div class="card"><div class="head"><div><h2>To review</h2><div class="sub">Matches a scan wasn't sure of, and tags a file says differently from the library. Nothing changes until you choose.</div></div><div class="right" id="inboxRight"></div></div><div id="inboxList"></div></div>
    </div>
    <div id="toolsJarvis" hidden>
      <div class="lib-bar toolbar">
        <span class="small mute ell">Your phone's music assistant — playback, library queries, research, and curation streamed live.</span>
        <span class="grow"></span>
        <div class="row" style="gap:8px;flex-wrap:wrap">
          <span class="pill" id="jarvisBadge">Connecting…</span>
          <button class="pill" id="jarvisTts" title="Toggle voice replies on the phone">Phone voice</button>
          <button class="ghost" id="jarvisClear" title="Clear conversation history">Clear</button>
          <button class="ghost" id="jarvisCfgBtn" title="Configure AI provider in Phone Settings">AI settings</button>
        </div>
      </div>
      <div id="jarvisOffline" hidden></div>
      <div id="jarvisMain" class="jarvis-shell card">
        <div id="jarvisThread" class="jarvis-thread" aria-live="polite"></div>
        <form id="jarvisForm" class="jarvis-composer">
          <textarea id="jarvisInput" rows="1" placeholder="Ask Jarvis to play, queue, search, or inspect your library…"></textarea>
          <div class="jarvis-comp-foot">
            <label class="row small mute" style="gap:6px;cursor:pointer"><input type="checkbox" id="jarvisSpeakChk">Speak reply on phone</label>
            <span class="grow"></span>
            <span class="tiny mute">Enter to send · Shift+Enter for newline</span>
            <button type="submit" class="primary" id="jarvisSend">Send</button>
          </div>
        </form>
      </div>
    </div>
  </section>

  <!-- ── Audio & DSP (Phase B4) ── -->
  <section class="page" data-page="audio" hidden>
    <div class="page-bar">
      <p class="page-sub ell">10-band equalizer, Dynamism enhancement, and Punch controls live on the phone.</p>
      <div class="right" id="audioHeadRight"></div>
    </div>
    <div id="audioBody"></div>
  </section>


  <!-- ── Settings: one page for both devices, grouped by what each setting is for ── -->
  <section class="page" data-page="settings" hidden>
    <div class="lib-bar toolbar" id="setBar">
      <input type="search" id="setQ" placeholder="Search settings" aria-label="Search settings">
      <div class="seg" id="setDev" role="group" aria-label="Device"><button data-d="phone" aria-pressed="false" title="What the phone does, and what it shares with this computer. Click again to see everything">Phone</button><button data-d="mac" aria-pressed="false" title="What this computer does, and what it shares with the phone. Click again to see everything">Computer</button><button data-d="both" aria-pressed="false" title="Only what the phone and this computer do together: pairing, reaching the computer, transfers. Click again to see everything">Both</button></div>
      <span class="grow"></span>
      <span class="tiny faint" id="ver"></span>
      <span class="tiny mute num" id="setMeta"></span>
      <button class="ghost" id="setRefresh" title="Read the phone's settings again">Refresh</button>
    </div>
    <div class="set-layout">
      <nav class="set-rail" id="setRail" aria-label="Settings groups"></nav>
      <div class="set-main">
        <div id="setState"></div>
        <div id="setGroups"></div>
        <div class="state empty" id="setNone" hidden><b>No settings match</b><div>Try other words, or clear the filters.</div></div>
      </div>
    </div>
    <!-- This Mac's own blocks; settings.js moves each into its group. -->
    <div hidden id="setMacBlocks">
      <div class="card" data-block="locations" data-group="library" data-device="mac" data-keywords="folder folders drive drives disk volume location locations scan master music library files mac write tags fingerprint chromaprint">
        <div class="head"><div><h2>Folders and drives</h2><div class="sub">Where the library's songs are. The same song in several places is one song, with a file in each.</div></div><div class="right"><button class="ghost" id="locAdd">Add a folder or drive…</button></div></div><div id="locList"></div><div id="locFoot"></div>
      </div>
      <div class="card" data-block="backup" data-group="library" data-device="mac" data-keywords="backup back up restore snapshot schedule drive copy database catalogue safety">
        <div class="head"><div><h2>Backup</h2><div class="sub">This computer's library in one folder, on a drive or anywhere you like, and back again.</div></div><div class="right" id="bkRight"></div></div>
        <div id="bkBody"></div>
      </div>
      <div class="card" data-block="mcp" data-group="library" data-device="mac" data-keywords="mcp claude other apps tools ai assistant model context protocol api automation">
        <div class="head"><div><h2>Other apps</h2><div class="sub">Let Claude or another MCP client on this computer search your library and fix its details.</div></div><div class="right" id="mcpRight"></div></div>
        <label class="opt" style="cursor:pointer;border-top:0"><div><div class="t">Let other apps use the library</div><div class="x">Only apps on this computer you connect. Changes to several songs, or to the phone's, wait for you in Library → To review.</div></div><span class="switch"><input type="checkbox" id="mcpOn"><span></span></span></label>
        <div id="mcpBody"></div>
      </div>
      <div class="card" data-block="sound" data-group="playback" data-device="phone" data-keywords="equaliser equalizer eq punch acoustic index dsp preset sound">
        <div class="head"><div><h2>Equaliser, Punch and the acoustic index</h2><div class="sub">They have their own page, with the curve and a live preview.</div></div><div class="right"><button class="ghost" id="setOpenSound">Open Sound</button></div></div>
      </div>
      <div class="card" data-block="pair" data-group="sync" data-device="both" data-keywords="pin qr pair pairing address ip connect">
        <div class="head"><div><h2>Phone connection</h2><div class="sub">How a new phone pairs with this computer.</div></div><div class="right" id="pairRight"></div></div><div id="pairCard"></div>
      </div>
      <div class="card" data-block="household" data-group="sync" data-device="mac" data-keywords="household computers computer server nas peer peers pair sync devices keys remove other mac linux">
        <div class="head"><div><h2>Household</h2><div class="sub">Other computers share one library with this one. Each device paired here has its own key.</div></div><div class="right" id="hhRight"></div></div><div id="hhBody"></div>
      </div>
      <div class="card" data-block="layout" data-group="sync" data-device="mac" data-keywords="layout role companion player keep everything server where music lives library files copies storage space mark pin stream streaming cache clear limit">
        <div class="head"><div><h2>How your library works</h2><div class="sub">Every device sees every song. This is what this computer is, and which files it keeps.</div></div><div class="right" id="layRight"></div></div><div id="layBody"></div>
      </div>
      <div class="card" data-block="remote" data-group="sync" data-device="both" data-keywords="remote relay iroh away internet p2p">
        <div class="head"><div><h2>Remote access</h2><div class="sub">How the phone reaches this computer away from home.</div></div><div class="right" id="remoteRight"></div></div><div id="remoteCard"></div>
      </div>
      <div class="card danger-zone" data-block="unpair" data-group="sync" data-device="both" data-keywords="unpair forget reset danger">
        <div class="head"><h2>Unpair</h2></div><div id="dangerCard"></div>
      </div>
      <div class="card" data-block="logins" data-group="downloads" data-device="both" data-keywords="qobuz deezer soulseek login logins account accounts password arl token username email sign in credentials household">
        <div class="head"><div><h2>Logins</h2><div class="sub">One Qobuz, Deezer and Soulseek login for the whole household: set it here or on any phone or computer, and every one uses it. The server only passes it on, sealed.</div></div><div class="right" id="loginsRight"></div></div>
        <div id="loginsCard"></div>
      </div>
      <div class="card" data-block="artistpics" data-group="discovery" data-device="mac" data-keywords="artist artists picture pictures photo photos image images deezer avatar">
        <div class="head"><div><h2>Artist pictures</h2><div class="sub">For the Companion's artist tiles. The phone's own screens don't change.</div></div></div>
        <label class="opt" style="cursor:pointer;border-top:0"><div><div class="t">Show artist pictures</div><div class="x">The phone looks each artist up once on Deezer's free API, by name only and without the VPN, like new releases. Off, artists show their initial.</div></div><span class="switch"><input type="checkbox" id="artistPics"><span></span></span></label>
      </div>
      <div class="card" data-block="selfupdate" data-group="mac" data-device="mac" data-keywords="update updates upgrade version github release new companion restart">
        <div class="head"><div><h2>Companion updates</h2><div class="sub">New versions of this app, from its GitHub releases.</div></div><div class="right" id="cuRight"></div></div>
        <div id="cuBody"></div>
        <label class="opt" style="cursor:pointer"><div><div class="t">Check daily</div><div class="x">Once a day this computer asks GitHub whether a newer Companion is out. Nothing installs until you click Update &amp; restart. The phone checks for its own updates.</div></div><span class="switch"><input type="checkbox" id="cuAuto"><span></span></span></label>
      </div>
      <div class="card" data-block="general" data-group="mac" data-device="mac" data-keywords="theme appearance light dark mode notifications login startup launch">
        <div class="head"><h2>General</h2></div>
        <div class="opt" style="border-top:0"><div><div class="t">Theme</div><div class="x">Auto follows this computer's setting. This changes only the Companion page, not the phone app.</div></div><div class="seg" id="themeSeg" role="group" aria-label="Theme"><button type="button" data-t="auto">Auto</button><button type="button" data-t="light">Light</button><button type="button" data-t="dark">Dark</button></div></div>
        <label class="opt" id="notifyRow" style="cursor:pointer"><div><div class="t">Notifications</div><div class="x">When tracks arrive, a build finishes or the phone installs an update.</div></div><span class="switch"><input type="checkbox" id="notify"><span></span></span></label>
        <label class="opt" id="loginRow" style="cursor:pointer"><div><div class="t" id="loginT">Open at login</div><div class="x" id="loginX">Start in the background when you log in to this computer.</div></div><span class="switch"><input type="checkbox" id="login"><span></span></span></label>
      </div>
      <div class="card" data-block="page" data-group="mac" data-device="mac" data-keywords="other devices browser remote page sign in code tablet laptop server web access signed in sessions">
        <div class="head"><div><h2>Other devices</h2><div class="sub">Open this page in a browser on another computer, tablet or phone.</div></div><div class="right" id="pageRight"></div></div>
        <label class="opt" style="cursor:pointer;border-top:0"><div><div class="t">Open this page to other devices</div><div class="x">Each browser signs in once with a code from here, from the phone, or from <span class="mono">maian page-link</span>.</div></div><span class="switch"><input type="checkbox" id="pageOn"><span></span></span></label>
        <div id="pageBody"></div>
      </div>
      <div class="card" data-block="services" data-group="mac" data-device="mac" data-keywords="services background discovery usb cable analysis offload ffmpeg awake sleep low power cores">
        <div class="head"><div><h2>Background services</h2><div class="sub">Turn off what you don't need. Switches are remembered.</div></div><div class="right" id="svcRight"></div></div><div class="svcs" id="svcs"></div>
      </div>
      <div class="card" data-block="care" data-group="advanced" data-device="phone" data-keywords="database wipe clear index dsp features pca recompute cache artwork preview backup restore maintenance">
        <div class="head"><div><h2>Database, caches and backup</h2><div class="sub">Clear the phone's library index, DSP features or caches, wipe its database, or back it up to this computer. Your music files are never touched.</div></div><div class="right"><button class="ghost" id="setOpenCare">Open on Network</button></div></div>
      </div>
      <div class="card" data-block="rawcfg" data-group="advanced" data-device="phone" data-keywords="raw configuration config.toml toml file advanced" data-needs="config.raw_read">
        <div class="head"><div><h2>Raw configuration</h2><div class="sub">Edits the phone's config.toml directly; saved exactly as typed.</div></div><div class="right"><button class="ghost" id="setRawCfg">Edit config.toml…</button></div></div>
      </div>
    </div>
  </section>

  <!-- ── Now playing on the phone (v3): only while the link is live ── -->
  <div class="mini" id="mini" hidden aria-label="Now playing">
    <div class="who-np">
      <button class="art-btn" id="miniOpen" title="Now playing and up next" aria-label="Open Now playing" aria-controls="qd"><span class="art" id="miniArt"></span></button>
      <div class="meta"><button class="ttl ell" id="miniTitle" title="Now playing and up next" aria-controls="qd"></button><div class="sub ell" id="miniSub"></div></div>
    </div>
    <div class="mid">
      <div class="ctl">
      <div class="mode-sw" id="miniMode" role="group" aria-label="Play mode" data-on="" hidden><i class="mode-thumb" aria-hidden="true"></i><button type="button" data-m="shuffle" aria-pressed="false" aria-label="Shuffle"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M16 3h5v5M4 20 21 3M21 16v5h-5M15 15l6 6M4 4l5 5"/></svg></button><button type="button" data-m="autoplay" aria-pressed="false" aria-label="Auto-Play"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 3l1.8 4.7 4.7 1.8-4.7 1.8L12 16l-1.8-4.7L5.5 9.5l4.7-1.8z"/><path d="M19 15l.7 1.8 1.8.7-1.8.7L19 20l-.7-1.8-1.8-.7 1.8-.7z"/></svg></button></div>
      <button class="ib" id="miniPrev" title="Previous (⇧←)" aria-label="Previous"><svg viewBox="0 0 24 24"><path d="M6 5h2v14H6zM20 5.5v13L9.5 12z"/></svg></button>
      <button class="ib big" id="miniPlay" title="Play" aria-label="Play"><svg viewBox="0 0 24 24" id="miniPlayIco"><path d="M8 5.2v13.6L19 12z"/></svg><svg viewBox="0 0 24 24" id="miniPauseIco" hidden><path d="M7 5h3.5v14H7zM13.5 5H17v14h-3.5z"/></svg></button>
      <button class="ib" id="miniNext" title="Next (⇧→)" aria-label="Next"><svg viewBox="0 0 24 24"><path d="M16 5h2v14h-2zM4 5.5v13L14.5 12z"/></svg></button>
      <button class="ib tog" id="miniRep" hidden aria-pressed="false" title="Repeat" aria-label="Repeat"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m17 2 4 4-4 4"/><path d="M3 11v-1a4 4 0 0 1 4-4h14"/><path d="m7 22-4-4 4-4"/><path d="M21 13v1a4 4 0 0 1-4 4H3"/></svg><i class="one">1</i></button>
      </div>
      <div class="scrub"><span class="num" id="miniPos">0:00</span><div class="bar-wrap"><div class="seek" id="miniBar" role="slider" tabindex="0" aria-label="Position" aria-valuemin="0" aria-valuemax="0" aria-valuenow="0" aria-valuetext="0:00"><div class="seek-track"><i class="seek-ghost"></i><i class="seek-fill"></i></div><i class="seek-knob"></i></div><span class="bar-tip" id="miniTip" hidden></span></div><span class="num" id="miniDur">0:00</span></div>
    </div>
    <div class="tail">
      <button class="lab-btn" id="miniLyrics" aria-pressed="false" aria-controls="qd" title="Lyrics of this song"><small>LYRICS</small><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M4 4h16v12H9l-5 4z"/><path d="M8 8h8"/><path d="M8 12h5"/></svg></button>
      <button class="lab-btn" id="miniQual" hidden aria-haspopup="menu"></button>
      <button class="lab-btn plays-on" id="miniOn" aria-haspopup="menu"></button>
      <button class="badge warn mini-boost" id="miniBoost" hidden title="Dynamism active boost — click for Sound"></button>
      <span class="tail-sep" aria-hidden="true"></span>
      <button class="q-btn" id="miniQueue" hidden aria-pressed="false" aria-controls="qd" aria-label="Up next"><svg viewBox="0 0 24 24"><path d="M3 5h13v2H3zM3 11h13v2H3zM3 17h8v2H3zM14 15.2v6.6l6-3.3z"/></svg><span id="miniQueueN"></span></button>
      <span id="miniMore"></span>
    </div>
  </div>

  <!-- ── The phone's queue (v3 step 4): a drawer from the mini-player ── -->
  <aside class="qd" id="qd" aria-label="Now playing on the phone">
    <div class="qd-head">
      <div class="grow"><h2>Now playing</h2><div class="small mute" id="qdSub"></div></div>
      <span id="qdMore"></span>
      <button class="ghost icon" id="qdClose" title="Close (Esc)" aria-label="Close"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"><path d="M6 6l12 12M18 6 6 18"/></svg></button>
    </div>
    <div class="np" id="np"></div>
    <div class="qd-tabs" id="qdModeWrap" hidden>
      <div class="seg" id="qdMode"><button data-m="list" class="on">Queue</button><button data-m="roadmap">Roadmap</button><button data-m="lyrics">Lyrics</button></div>
    </div>
    <div class="qd-find" id="qdFindWrap"><input type="search" id="qdFind" placeholder="Find a track to queue…" autocomplete="off"><div class="qd-found" id="qdFound"></div></div>
    <div class="qd-list" id="qdList"></div>
    <div class="qd-roadmap" id="qdRoadmap" hidden></div>
    <div class="qd-lyrics" id="qdLyrics" hidden tabindex="-1" aria-label="Lyrics"></div>
  </aside>
  <div class="qd-scrim" id="qdScrim"></div>

  </main>
</div>
<input type="file" id="file" multiple hidden>
<input type="file" id="apkFile" accept=".apk" hidden>
<div class="veil">Drop tracks to send them to the phone,<br>or an APK to offer it as an update</div>
<script type="module" src="/js/app.js"></script>
</body>
</html>
''';

/// The page as another device gets it (5.0 B2): marked, so its script
/// leaves out what only works at this computer.
final remotePageHtml = uiHtml.replaceFirst(
  '<meta charset="utf-8">',
  '<meta charset="utf-8">\n<meta name="maian-remote" content="1">',
);

/// The sign-in screen's own rules: no script at all, and its form posts
/// only back here.
const signInCsp =
    "default-src 'none'; style-src 'unsafe-inline'; img-src data:; "
    "form-action 'self'; base-uri 'none'; frame-ancestors 'none'";

/// What another device sees before it has signed in. [wrong]: the code
/// it sent didn't work.
String signInHtml({bool wrong = false}) =>
    """<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="dark light">
<title>Sign in · Mai An Companion</title>
<style>
:root{--bg:#0b0b0d;--card:#17171a;--ink:#f5f5f7;--mute:#9a9aa3;--line:#2a2a2f;--accent:#ffd60a;--bad:#ff6b5e}
@media (prefers-color-scheme: light){:root{--bg:#f4f4f7;--card:#fff;--ink:#18181b;--mute:#6b6b74;--line:#e0e0e6;--accent:#e6b800;--bad:#c9372c}}
*{box-sizing:border-box}
body{margin:0;min-height:100vh;display:grid;place-items:center;background:var(--bg);color:var(--ink);font:15px/1.45 system-ui,-apple-system,"Segoe UI",sans-serif;padding:20px}
main{width:100%;max-width:380px;background:var(--card);border:1px solid var(--line);border-radius:16px;padding:28px}
h1{font-size:20px;margin:0 0 6px}
p{color:var(--mute);margin:0 0 18px}
label{display:block;font-weight:600;margin-bottom:6px}
input{width:100%;font:600 22px/1 ui-monospace,Menlo,monospace;letter-spacing:.18em;text-transform:uppercase;padding:12px;border-radius:10px;border:1px solid var(--line);background:var(--bg);color:var(--ink)}
input:focus{outline:2px solid var(--accent);outline-offset:1px}
button{margin-top:14px;width:100%;padding:12px;border:0;border-radius:10px;background:var(--accent);color:#151200;font:600 15px system-ui,sans-serif;cursor:pointer}
.bad{color:var(--bad);margin:10px 0 0}
ol{color:var(--mute);padding-left:20px;margin:18px 0 0;font-size:13px}
</style>
</head>
<body>
<main>
<h1>Mai An Companion</h1>
<p>This browser needs a sign-in code from the computer.</p>
<form method="post" action="/signin">
<label for="code">Sign-in code</label>
<input id="code" name="code" autocomplete="one-time-code" autocapitalize="characters" spellcheck="false" maxlength="12" required autofocus>
${wrong ? '<div class="bad" role="alert">That code didn\'t work. Codes last five minutes and work once.</div>' : ''}
<button type="submit">Sign in</button>
</form>
<ol>
<li>On the phone: Mai An → Companion → Open the computer's page.</li>
<li>Or on the computer's page: Settings → Other devices → New code.</li>
<li>Or in a terminal on the computer: <code>maian page-link</code>.</li>
</ol>
</main>
</body>
</html>
""";

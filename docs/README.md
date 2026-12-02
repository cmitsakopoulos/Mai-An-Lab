# Mai An documentation

These are the technical notes behind Mai An. They cover how it's built, why
it was built that way, and the plans each part was built from. To install
and use Mai An, start at the [main README](../README.md).

## Each part

| Part | Read |
|---|---|
| The Android app (Flutter) | [mai_an_flutter/README.md](../mai_an_flutter/README.md): build, signing, the code by folder, native code, tests |
| The Mac Companion | [mai_an_mac/README.md](../mai_an_mac/README.md): install, the page, how the phone connects, the USB cable link, the command line |
| The Soulseek engine | [soulseek_engine/README.md](../soulseek_engine/README.md): the VPN lock, build, testing against Soulfind |

## Reference

| Document | What it covers |
|---|---|
| [THIRD_PARTY.md](../mai_an_flutter/docs/THIRD_PARTY.md) | Every outside source, translated algorithm and library, with its licence. |
| [SOULSEEK_ENGINE_CONTRACT.md](../mai_an_flutter/docs/SOULSEEK_ENGINE_CONTRACT.md) | The interface between the app and the engine APK (AIDL, API version 2). |
| [SOULSEEK_INVESTIGATION.md](../mai_an_flutter/docs/SOULSEEK_INVESTIGATION.md) | Why Soulseek is built the way it is: the network's rules, the VPN-only design, the evidence log. |
| [PORT_MAP.md](../mai_an_flutter/docs/PORT_MAP.md) | The port from the Python (Flet) app: the data contract, the decisions, the module map. |
| [RELEASING.md](RELEASING.md) | How work is branched, versioned and released, and the phone ↔ Mac link protocol. |
| [HOME_SERVER_PLAN.md](HOME_SERVER_PLAN.md) | The plan after 3.2: Companion redesign (3.3), one relational library and play anywhere (4.0), MCP and backups (4.1), home server (5.0). |
| [RELEASE_PLAN.md](../mai_an_flutter/docs/RELEASE_PLAN.md) | What 3.0.0 needed: signing, backups, the icon, packaging for the Mac, moving the pre-release app. |

## Archived plans

These are kept as the record of how each part was built. They describe the
plan at the time, not necessarily the code today.

| Document | What it was |
|---|---|
| [PORT_HISTORY.md](../mai_an_flutter/docs/PORT_HISTORY.md) | Phases 0–5 of the port: sizes, golden tests, the first audit. |
| [SOULSEEK_M3_M4_PLAN.md](../mai_an_flutter/docs/SOULSEEK_M3_M4_PLAN.md) | Sharing, uploads, chat and rooms: what made Mai An a full Soulseek client. |
| [SETTINGS_REDESIGN.md](../mai_an_flutter/docs/SETTINGS_REDESIGN.md) | Rebuilding every Settings page on one kit. |

## Images

`images/` holds the screenshots used in the READMEs. The Mac ones come from
`mai_an_mac/tool/demo.dart` (made-up data) and `tool/shot.js`.

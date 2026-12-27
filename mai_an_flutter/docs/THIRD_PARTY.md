# Third-Party Code, Sources & Package Candidates (§12)

Code the port copies, translates, or depends on, for attribution in Settings → About and repository notices. Add a row whenever outside code or a published template comes in, before committing.

## Ported or copied into the source tree

| What | Where in the port | Source | License |
|---|---|---|---|
| tinytag 2.3.2: ID3, MPEG, FLAC, Ogg, WAVE, MP4 parsers (translated line-by-line) | `lib/scan/tinytag.dart` (licence text in header) | https://github.com/tinytag/tinytag (PyPI `tinytag==2.3.2`) | MIT, © 2014–2026 Tom Wallroth, Mat (mathiascode) et al. |
| `flet_audio_service` extension (audio handler, Kotlin notifications, artwork, PCM decoder) | `lib/player/audio_handler.dart`, `packages/maian_native` | This repository (the Flet app's own extension) | Project's license |
| Unicode data tables (NFKD fold, casefold, lower/title, decimal/non-decimal digits, canonical decompositions/combining classes) generated from Python's `unicodedata` & `str` | `lib/core/nfkd_fold_table.dart`, `lib/core/nfkd_casefold_table.dart`, `lib/core/py_unicode_tables.dart`, `lib/core/nfc_table.dart` | Unicode Character Database 15.1, via CPython | Unicode License v3 (data) |
| tomlkit 0.15.2: `InlineTable.as_string` translated; remaining editing behaviour reproduced from outputs | `lib/core/config_file.dart` (licence text above `_InlineTable`) | https://github.com/python-poetry/tomlkit (PyPI `tomlkit==0.15.2`) | MIT, © 2018 Sébastien Eustace |
| CPython `math.hypot` (`vector_norm` in `Modules/mathmodule.c`) translated | `lib/core/py_num.dart` `pyHypot` | https://github.com/python/cpython (3.13) | PSF License v2 |
| CPython `difflib.SequenceMatcher.ratio` translated | `lib/core/py_difflib.dart` | https://github.com/python/cpython (3.13, `Lib/difflib.py`) | PSF License v2 |
| `config.toml` template: streamrip's `config.toml` plus app sections (`utils/config.toml`, copied as-is) | `assets/config_template.toml` | https://github.com/nathom/streamrip (via Flet app) | GPL-3.0 (streamrip). Kept as-is for v3.0.0: this project is GPL-3.0 too, so the licences match ([PORT_MAP.md §6](PORT_MAP.md#6-decisions)) |
| streamrip-derived filename cleaning (`clean_filename`: behaviour-only, no code copied) | `lib/downloads/file_names.dart` | https://github.com/nathom/streamrip | GPL-3.0 upstream; clean-room implementation. Check before porting anything else from streamrip |
| CPython `re` semantics (`\s`, `\w`, `\b`, `IGNORECASE`, `.`, `$`, `MULTILINE`) & `json.dumps` defaults (behaviour-only, no code copied) | `lib/core/py_re.dart`, `lib/core/py_re_tables.dart`, `lib/core/py_json.dart` | CPython `re` / `json` | PSF License v2; no code copied |
| numpy float32 reduction order (`mean`/`std`) and `np.corrcoef` arithmetic (behaviour-only, bit-checked, no code copied) | `lib/stations/acoustic_geometry.dart` | https://github.com/numpy/numpy (2.4) | BSD-3-Clause; no numpy code copied |

## The Soulseek engine (separate APK, `soulseek_engine/`)

| What | Where | Source | License |
|---|---|---|---|
| Soulseek.NET 10.0.2: the whole Soulseek protocol, used as a library | `soulseek_engine/` (every engine, from source with the patches in `deps/`; the test tools use NuGet `Soulseek`) | https://github.com/jpdillingham/Soulseek.NET | GPL-3.0-only with §7 Additional Terms (read in full 2026-12-01, from the NuGet package's `LICENSE`). A modified version, so terms 3 and 4 apply too: the notice is in Settings → About and `soulseek_engine/README.md` (3a, 3b), each changed file says what changed (3c, `soulseek_engine/deps/*.patch`), and the engine has its own name (4a). Also met: notices visible in the interface (2a: Settings → About → Soulseek engine, and the Licenses page); the full licence with every copy (2d: `soulseek_engine/LICENSE`, `assets/LICENSE` in the engine APK, `mai_an_flutter/assets/licenses/soulseek_net_LICENSE.txt`); a client version unique to us (5: `20261201`, `ServerConfig.DefaultClientVersion`, changeable in Settings → Account → Soulseek); no claim of endorsement (4e) |
| .NET for Android runtime and base libraries, shipped inside the engine APK | `soulseek_engine/` | https://github.com/dotnet/android, https://github.com/dotnet/runtime | MIT |
| Soulfind (development only, never shipped): the local test server | `~/Developer/soulfind`, see `soulseek_engine/README.md` | https://github.com/soulfind-dev/soulfind | GPL-3.0-or-later |

## The Mac companion (`mai_an_mac/`)

| What | Where | Source | License |
|---|---|---|---|
| libusb 1.0 (Homebrew build): the USB cable link (AOA handshake and bulk transfers), loaded through `dart:ffi` | `src/usb_host.dart`; the dylib is bundled in `Mai An Companion.app/Contents/Resources` by `tool/make_app.sh` | https://libusb.info, https://github.com/libusb/libusb | LGPL-2.1-or-later. Used unmodified as a separate shared library, which the user can replace; the licence ships as `Contents/Resources/libusb-COPYING.txt` |
| `maian_p2p` Rust crates (`iroh` 1.5, `tokio`, `rustls`, `ring`, `qrcode`, `rqrr`, `serde_json`, `jni`, and transitive crates): encrypted P2P remote link and QR pairing, loaded through `dart:ffi` on both Android and macOS | `maian_p2p/`; built as `libmaian_p2p.so` (Android) and `libmaian_p2p.dylib` (macOS) | https://github.com/n0-computer/iroh (and crates.io) | Permissive (MIT / Apache-2.0 / ISC / BSD / Zlib / Unicode-3.0). Full crate list and licence texts are generated by `maian_p2p/collect_licenses.py` and ship in `maian_p2p/THIRD_PARTY_LICENSES.txt`, `mai_an_flutter/assets/licenses/maian_p2p_LICENSES.txt` (shown in Settings → About → Licenses), and `Contents/Resources/maian_p2p-LICENSES.txt` inside the Mac app |
| `opusic-sys` 0.7 with libopus 1.6.1, and `symphonia` 0.6: the phone's Opus copies of the songs it streams | `maian_p2p/opus_copy/`; part of `libmaian_p2p.so` (Android only) | https://opus-codec.org, https://github.com/DoumanAsh/opusic-sys, https://github.com/pdeljanov/Symphonia | libopus and `opusic-sys`: BSD-3-Clause. Symphonia: MPL-2.0, used unmodified. Texts in the same files as above |
| ffmpeg (not bundled): audio analysis and AAC conversion, run as a separate program the user installs | `src/ffmpeg.dart` | https://ffmpeg.org | LGPL-2.1-or-later / GPL-2.0-or-later, depending on the user's build |

## Templates, algorithms & guidance adopted

| What | Where | Source | License |
|---|---|---|---|
| Strict analyzer modes (`strict-casts`, `strict-inference`, `strict-raw-types`) on `flutter_lints` | `analysis_options.yaml` | dart.dev, "Customizing static analysis" | BSD-3-Clause |
| `ReorderableListView` with `ReorderableDragStartListener` handles | `lib/library/browse_view.dart` | Flutter SDK (Material) | BSD-3-Clause |
| Cyclic Jacobi eigenvalue method (Jacobi 1846; Press et al., *Numerical Recipes* §11.1) | `lib/stations/acoustic_geometry.dart` `_symmetricEigen` | Textbook algorithm | Algorithm only; no code copied |
| SVD sign convention (`svd_flip`, `u_based_decision=False`) | `lib/stations/acoustic_geometry.dart` | scikit-learn docs | BSD-3-Clause; convention only |
| Blowfish block cipher (Schneier 1993) & AES-128 block cipher (FIPS 197) for Deezer CDN stream decryption and fallback URL encryption | `lib/sources/deezer_crypto.dart` | Standard published specifications (public domain / NIST FIPS 197) | Specifications only; clean-room pure Dart, bit-verified against `pycryptodomex` |
| On-phone DSP: radix-2 FFT with real-input packing (Cooley–Tukey 1965), Hann window, Slaney-style mel filterbank, orthonormal DCT-II, median-filter HPSS (Fitzgerald 2010), Krumhansl–Schmuckler key profiles (1982), spectral-flux onset autocorrelation tempo | `lib/analysis/fft.dart`, `lib/analysis/audio_features.dart` | Textbook algorithms, as used by this repository's `utils/dsp.py` | Algorithms only; clean-room pure Dart (no `fftea` or FFI needed), verified against `dsp.py` on synthetic and real audio |
| FLAC Vorbis Comment/PICTURE, ID3v2.3, and ISO BMFF MP4 `ilst`/`covr` container tag writing | `lib/sources/tagger.dart` | Standard container specs (Xiph FLAC/Vorbis, ID3v2.3, ISO/IEC 14496-12) | Specifications only; clean-room pure Dart (no external tagging package needed), round-trip verified against `tinytag` and `mutagen` |

## pub.dev dependencies

`sqlite3`, `path_provider`, `audio_service`, `just_audio`, `audio_session`, `permission_handler`, `toml`, `flutter_markdown_plus`, `url_launcher`, `flutter_tts`, `speech_to_text`, `crypto`.
Licences ship via Flutter's `LicenseRegistry` (`showLicensePage` in Settings → About).

## Candidates for upcoming phases (not yet evaluated)

None open. (Phase 6d's DSP candidate `fftea` was not needed: a small pure-Dart FFT matched `dsp.py` to ~3e-6 relative on real music.)

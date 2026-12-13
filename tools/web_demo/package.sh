#!/bin/bash
# Copies what a browser needs from the last build into DEST, for hosting under
# any path: the app, the engine (CanvasKit, both the Chromium and the generic
# build), SQLite, the asset bundle, and a page that shows a loading line until
# the first frame. Leaves out symbols, the deprecated service worker, the
# skwasm builds (this is a dart2js build) and the template's icons.
# Usage: package.sh DEST
set -euo pipefail
DEST=${1:?destination folder}
HERE=$(cd "$(dirname "$0")" && pwd)
B=$HERE/work/mai_an_flutter/build/web
[ -f "$B/main.dart.js" ] || { echo "build first: ./build.sh" >&2; exit 1; }
rm -rf "$DEST" && mkdir -p "$DEST/canvaskit/chromium"
cp "$B/main.dart.js" "$B/flutter.js" "$B/sqlite3.wasm" "$DEST/"
cp -R "$B/assets" "$DEST/"
cp "$B/canvaskit/canvaskit.js" "$B/canvaskit/canvaskit.wasm" "$DEST/canvaskit/"
cp "$B/canvaskit/chromium/canvaskit.js" "$B/canvaskit/chromium/canvaskit.wasm" "$DEST/canvaskit/chromium/"
# Flutter's text fonts, served from here instead of fonts.gstatic.com: Roboto
# and the symbol fallback the screens use (Apache 2.0 and OFL). Other scripts'
# fallbacks are not hosted, so the page never calls out.
for f in roboto/v32/KFOmCnqEu92Fr1Me4GZLCzYlKw.woff2 \
         notosanssymbols/v43/rP2up3q65FkAtHfwd-eIS2brbDN6gxP34F9jRRCe4W3gfQ8gb_VFRkzrbQ.woff2; do
  [ -f "$HERE/assets/fonts/$f" ] || curl -fsSL --create-dirs -o "$HERE/assets/fonts/$f" "https://fonts.gstatic.com/s/$f"
  mkdir -p "$DEST/fonts/$(dirname "$f")" && cp "$HERE/assets/fonts/$f" "$DEST/fonts/$f"
done
# The build's own loader config, without the service worker.
CFG=$(grep -o '_flutter.buildConfig = .*;' "$B/flutter_bootstrap.js")
cat > "$DEST/index.html" <<HTML
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<title>Mai An · web demo</title>
<base href="./">
<style>
  html, body { margin: 0; height: 100%; background: #000; }
  #boot { position: fixed; inset: 0; display: grid; place-items: center; color: #9a9a9a;
          font: 14px/1.4 system-ui, sans-serif; letter-spacing: .02em; }
</style>
</head>
<body>
<div id="boot">Starting Mai An…</div>
<script src="flutter.js"></script>
<script>
$CFG
_flutter.loader.load({
  onEntrypointLoaded: async (engine) => {
    const app = await engine.initializeEngine({
      fontFallbackBaseUrl: new URL('fonts/', document.baseURI).href,
    });
    await app.runApp();
    document.getElementById('boot')?.remove();
  },
});
</script>
</body>
</html>
HTML
du -sh "$DEST"

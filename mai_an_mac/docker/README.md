# Mai An Companion in Docker

The Companion runs headless in a container built from the Linux bundle
(`Mai-An-Companion-<version>-linux-<x64|arm64>.tar.gz` from a release).

```sh
tar -xzf Mai-An-Companion-5.0.0-linux-x64.tar.gz   # gives mai-an-companion/
mkdir docker && cp Dockerfile compose.yaml docker/  # these two files
docker compose -f docker/compose.yaml up -d --build
```

Then on your phone, on the same Wi-Fi: **Hub → Devices & Sync → Add a computer →
Find it nearby**, and the PIN. The phone asks how the server syncs and which disk
the music goes on. Your other devices then know the server too.

- **The PIN** is the one you set as `MAIAN_PIN` in `compose.yaml`. Without it,
  the PIN is a new one at each start, in `docker compose logs`. Set your own, not
  the example's: whoever has it and is on your network can pair.

- **Host networking** (`network_mode: host`) is what lets the phone find
  it on the Wi-Fi: discovery uses UDP broadcasts. It works on Linux hosts;
  Docker Desktop on a Mac or Windows doesn't pass them.
- **Volumes:** `/data` keeps the catalogue, settings and pairing; mount it,
  or the phone has to pair again after every rebuild. `/music` is where
  songs from the phone are saved; point it at your music folder.
- **Its folders** must be writable by user 1000, which the container runs as:
  `sudo chown 1000:1000 /srv/music`. A second disk mounted into the
  container is offered on the phone too.
- **The page** opens from your phone (Hub → Devices & Sync), and at
  `http://localhost:8946` on the host. For another computer's browser,
  `docker compose exec mai-an /opt/mai-an-companion/bin/maian page-link` gives
  a link.
- **How it syncs:** the phone or the page asks once whether the server holds
  every song (Mirror), every song converted smaller (Mirror at lower res) or
  only what is added to it and marked (Independent). Or answer it up front by
  adding
  `"--sync", "mirror"` (or `"lower"`, with `"--sync-quality", "aac_256k"`,
  or `"independent"`) to `CMD`. Settings can change it later.
- **Soulseek** needs a VPN on the host (with host networking the container
  uses the host's connections). Without one the server refuses to log in and
  says so.
- **USB:** uncomment `devices` to pass the USB bus in. Wi-Fi and the remote
  link need nothing extra.
- **Updates:** the page's Update doesn't replace a container. Unpack the
  new bundle and run `up -d --build` again; `/data` carries over.

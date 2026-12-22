# Mai An Companion in Docker

The Companion runs headless in a container built from the Linux bundle
(`Mai-An-Companion-<version>-linux-<x64|arm64>.tar.gz` from a release).

```sh
tar -xzf Mai-An-Companion-5.0.0-linux-x64.tar.gz   # gives mai-an-companion/
mkdir docker && cp Dockerfile compose.yaml docker/  # these two files
docker compose -f docker/compose.yaml up -d --build
docker compose -f docker/compose.yaml logs -f       # the pairing PIN is here
```

- **Host networking** (`network_mode: host`) is what lets the phone find
  it on the Wi-Fi: discovery uses UDP broadcasts. It works on Linux hosts;
  Docker Desktop on a Mac or Windows doesn't pass them.
- **Volumes:** `/data` keeps the catalogue, settings and pairing; mount it,
  or the phone has to pair again after every rebuild. `/music` is where
  songs from the phone are saved; point it at your music folder.
- **The page** listens on the host's `127.0.0.1:8946`. From another
  computer: `ssh -L 8946:127.0.0.1:8946 you@the-host`, then open
  `http://localhost:8946`.
- **How it syncs:** the server asks once whether it holds every song
  (Mirror), every song converted smaller (Mirror at lower res) or only
  what is added to it and marked (Independent). In a container nobody sees
  the terminal, so the page asks, or answer it up front by adding
  `"--sync", "mirror"` (or `"lower"`, with `"--sync-quality", "aac_256k"`,
  or `"independent"`) to `CMD`. Settings can change it later.
- **Low power:** for a small machine, add `"--low-power", "on"` to `CMD`:
  the server only syncs the library and sends and receives songs. With the
  flag there, it is set again at every start; without it, the page and the
  phone decide.
- **USB:** uncomment `devices` to pass the USB bus in. Wi-Fi and the remote
  link need nothing extra.
- **Updates:** the page's Update doesn't replace a container. Unpack the
  new bundle and run `up -d --build` again; `/data` carries over.

# Mai An wake gateway

Wakes a sleeping phone so a computer in its household can reach it
(docs/archive/PLAN_5.1_NETWORK.md, N3). A Cloudflare Worker: it holds the Firebase
key that the public app must not contain, keeps nothing, and sends only an
empty high-priority "wake up". Everything else goes over iroh.

How it works: the phone registers its Firebase token and gets a **wake
ticket** (the token sealed with this gateway's key). It gives the ticket
only to computers it is paired with. A computer that needs the phone posts
the ticket to `/wake`. One wake per ticket per 20 s.

## Set it up (once)

1. **Firebase**, in a Google account made for Mai An:
   - console.firebase.google.com → Add project (Analytics off).
   - Add an Android app with package `com.mitsakopoulos.maianlab.mai_an_lab`.
     Don't download `google-services.json`: the app gets its options from
     the gateway.
   - Project settings → General: copy the app's **API key**, **App ID**,
     **Project ID** and **Sender ID** into `wrangler.toml`'s
     `FIREBASE_CONFIG`. These are public client options, not secrets.
   - Project settings → Service accounts → Generate new private key: a
     JSON file. Keep it out of git.
2. **Cloudflare** (free plan, no card): `npm i -g wrangler`, `wrangler login`.
3. From this folder:
   ```sh
   wrangler secret put FCM_SERVICE_ACCOUNT < path/to/service-account.json
   openssl rand -base64 32 | wrangler secret put TICKET_KEY
   wrangler deploy
   ```
   It prints the gateway's URL (`https://maian-wake.<you>.workers.dev`).
4. Put that URL in the phone's Companion & Sync → Wake-ups (or build it in
   as the default).

Changing `TICKET_KEY` voids every ticket; phones register again on their
own at next start.

## Test

`npm test` (Node 20+; Google is faked).

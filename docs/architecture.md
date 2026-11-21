# Architecture

OpenBeosound is a menu-bar app for macOS 14 or later, written in Swift with AppKit and SwiftUI and no
third-party code. It talks to the speakers over their local HTTP API (see [mozart-api.md](mozart-api.md)).

## Two faces, one model

- **Control**: the native popover and window. Volume, bass, treble, Beosonic, listening modes, directivity,
  loudness, transport and left/right test sounds. Backed by `PairModel`, which polls the speakers, works out
  which one is the primary and which side each stands on, and confirms every write by reading it back.
- **Full panel**: a web page (`web/`) in a `WKWebView` with every reading and control the API offers: speaker
  cards, the stereo pair window with a 2 Hz link monitor, the pairing wizard, the network scan and a raw API
  console. The same page also works in a normal browser while the app runs.

## Inside the process

```
                  ┌──────────────── OpenBeosound.app ────────────────┐
 WKWebView ──────▶│ panel listener, 127.0.0.1:<random>                │──▶ speakers, port 80 (REST)
 (web/)           │   PanelAuth → PanelBridge: page, /p/ proxy,       │──▶ speakers, port 9339 (WebSocket)
                  │   /ws/ bridge, /scan, /say, /info                 │
 speakers ───────▶│ test-sound listener, LAN, port 8790               │
 (fetch clips)    │   MediaBridge: GET /static/*.wav only             │
                  │                                                   │
                  │ PairModel ── SpeakerAPI ────────────────────────────┼─▶ speakers
                  │ Scanner, MediaKit, Updater, Uninstaller            │
                  └───────────────────────────────────────────────────┘
```

The speakers send no CORS headers, so the page cannot call them directly; the panel listener relays its calls.
The test-sound listener exists because the speakers download clips themselves: `overlay/play` takes a URL.

## Security model

The panel listener can control every speaker, so it must only ever serve the panel:

- It binds to 127.0.0.1 only.
- `PanelAuth`: the app opens the panel at `/session?t=<per-launch secret>`, which sets an `HttpOnly`,
  `SameSite=Strict` cookie. Every request and WebSocket upgrade needs that cookie, a `Host` of
  `127.0.0.1:<port>` (which defeats DNS rebinding) and, when present, a matching `Origin`.
- The proxy reaches private and link-local IPv4 addresses only, with GET, HEAD, PUT, POST or DELETE, never
  follows redirects, refuses `..` segments, and labels every answer as JSON or plain text so a device cannot
  serve script into the panel.
- Both listeners cap open connections, give each request 20 seconds, and bound header and body sizes. The
  LAN listener accepts no request bodies.

Updates: the release feed and an Ed25519 public key are written into `Info.plist` at build time. An update
archive is installed only if its signature verifies against that key, its build is newer, its bundle identifier
matches, and the running macOS is new enough. See [releasing.md](releasing.md).

## Source layout

| Folder | What |
|---|---|
| `Sources/OpenBeosound/App` | Entry point, `AppDelegate` (menu bar, windows, listeners), `Settings`, `Version`. |
| `Sources/OpenBeosound/Speaker` | `SpeakerAPI`: one HTTP call to a speaker, address validation. |
| `Sources/OpenBeosound/Models` | `PairModel` (the native UI's model), `ScanModel`. |
| `Sources/OpenBeosound/Discovery` | Subnet sweep, interface and subnet detection, ARP lookups. |
| `Sources/OpenBeosound/HTTP` | A small HTTP/1.1 server on `Network.framework`. |
| `Sources/OpenBeosound/WebSocket` | RFC 6455 framing, and the bridge from the panel to a speaker's WebSocket. |
| `Sources/OpenBeosound/Bridge` | What the two listeners serve: `PanelAuth`, `PanelBridge`, `MediaBridge`. |
| `Sources/OpenBeosound/Media` | Test sounds: tones and speech rendered with macOS `say`, written as WAV. |
| `Sources/OpenBeosound/Update`, `Uninstall` | Self-update and complete removal. |
| `Sources/OpenBeosound/Control`, `Panel`, `Settings`, `UI` | Views and windows. |
| `Sources/OpenBeosound/Support` | Logging, time formatting, request registry, local-network detection. |
| `Tests/OpenBeosoundTests` | Unit tests (Swift Testing). |
| `web/` | The full panel: `index.html`, `css/`, `js/` (plain scripts loaded in order), bundled fonts. |
| `Resources/` | App and menu bar icons. |
| `scripts/` | Build, test, release, icon generator, release signing key tool. |

## Conventions

- Every write the user makes is read back from the speaker before the UI says "applied".
- Left is shown on the left and right on the right, whatever order the speakers were added in.
- No third-party dependencies, no web fonts or scripts from the internet; the fonts are bundled (SIL OFL).
- User-visible changes get an entry in `CHANGELOG.md`; the app shows it in Settings › About.

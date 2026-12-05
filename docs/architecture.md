# Architecture

OpenBeosound is a menu bar app for macOS 14 or later, written in Swift with AppKit and SwiftUI and no
third-party dependencies. It talks to the speakers over their local HTTP API (see [mozart-api.md](mozart-api.md)).

## Control and the full panel

- **Control**: the native popover and window. Volume, bass, treble, Beosonic, listening modes, directivity,
  loudness, playback and left/right test sounds. Backed by `PairModel`, which polls the speakers, works out
  which one is the primary and which side each stands on, and confirms every setting it writes by reading it
  back.
- **Full panel**: a web page (`web/`) in a `WKWebView` with speaker cards, the stereo pair window with a 2 Hz
  link monitor, the pairing wizard, the network scan and a raw API console. The page keeps its own state and
  polls the speakers through the panel listener; it does not use `PairModel`.

## Inside the process

```
                  ┌──────────────── OpenBeosound.app ─────────────────┐
 WKWebView ──────▶│ panel listener, 127.0.0.1:<port>                  │──▶ speakers, port 80 (REST)
 (web/)           │   PanelAuth → PanelBridge: /session, page, /p/    │──▶ speakers, port 9339 (WebSocket)
                  │   proxy, /ws/ bridge, /scan/stream, /say, /info,  │
                  │   /media/recent                                   │
 speakers ───────▶│ test-sound listener, LAN, port 8790               │
 (fetch sounds)   │   MediaBridge: GET and HEAD /static/*.wav only    │
                  │                                                   │
                  │ PairModel ── SpeakerAPI ──────────────────────────┼──▶ speakers
                  │ Scanner, MediaKit, Updater, Uninstaller           │
                  └───────────────────────────────────────────────────┘
```

The speakers send no CORS headers, so the page cannot call them directly; the panel listener relays its calls.
The test-sound listener (port 8790 unless changed in **Settings › Sound tests**) exists because the speakers
download the test sounds and the full panel's speech clips themselves: `overlay/play` takes a URL.

The panel listener takes any free port at first launch. Later launches ask for the same port. The page keeps its
saved speakers and layout in the web view's storage, and that storage belongs to the origin, port included.

If that port is taken:

- By a second copy of the app: the panel runs on another port for this launch only, without its saved data. The
  saved port stays.
- By another program: the panel moves to a new port for good. It starts without its saved speakers and layout.

## Security model

The panel listener can control every speaker, so it must only ever serve the panel:

- It binds to `127.0.0.1` only.
- `PanelAuth`: the app opens the panel at `/session?t=<per-launch secret>`. That sets an `HttpOnly`,
  `SameSite=Strict` cookie. Every request and WebSocket upgrade needs:
  - that cookie
  - a `Host` of `127.0.0.1:<port>`, which defeats DNS rebinding. `localhost` is refused. It can also name
    `[::1]`, where another program can hold the same port.
  - a matching `Origin`, when one is sent
- The page's Content-Security-Policy, `script-src 'self'; object-src 'none'; base-uri 'none'`, runs script from
  the panel's own files only. The page escapes what devices send. If it ever missed something, injected script
  still would not run. The scripts set every event handler, as the policy ignores handlers in the markup.
- The proxy reaches private and link-local IPv4 addresses only, with GET, HEAD, PUT, POST or DELETE. It never
  follows redirects and refuses `..` segments. It labels every answer as JSON or plain text, so a device cannot
  serve script into the panel.
- The proxy and the app's own speaker calls read at most 8 MB of an answer, and stop a call whose answer has
  not arrived in full within its timeout, so a device that keeps sending cannot hold a call or fill memory.
- The network scan sweeps private and link-local ranges only, at most a /20 at a time.
- Both listeners:
  - cap open connections at 64
  - give a client 20 s to send each request
  - bound header and body sizes
  - read no new request from a client while its last answer is still being sent. A client that sends requests
    without reading holds one answer until its 20 s run out.
- The test-sound listener accepts no request bodies. One address may hold 8 of its connections. A ninth replaces
  that address's connection that has been idle longest since its last answer. If none is idle, the ninth is
  refused.

### Updates

- A build made by `scripts/release.sh` carries the URL of the update feed and an Ed25519 public key in its
  `Info.plist`.
- A build without them has updates turned off.
- An update archive is installed only if:
  - its signature verifies against that key
  - its build number is higher than the running one
  - its bundle identifier matches
  - the running macOS is new enough

See [releasing.md](releasing.md).

## Source layout

| Folder | What |
|---|---|
| `Sources/OpenBeosound/App` | Entry point, `AppDelegate` (menu bar, windows, listeners), `Settings`, `Version` and `UICheck` (debug builds only, see `scripts/ui-check.sh`). |
| `Sources/OpenBeosound/Speaker` | `SpeakerAPI`: one HTTP call to a speaker, address validation. |
| `Sources/OpenBeosound/Models` | `PairModel` (the Control view's model), `ScanModel`, `Selection` (which speakers the controls act on, which saved addresses are set aside and what a scan saves). |
| `Sources/OpenBeosound/Discovery` | Subnet sweep, interface and subnet detection, ARP lookups. |
| `Sources/OpenBeosound/HTTP` | A small HTTP/1.1 server on `Network.framework`. |
| `Sources/OpenBeosound/WebSocket` | RFC 6455 framing, and the bridge from the panel to a speaker's WebSocket. |
| `Sources/OpenBeosound/Bridge` | What the two listeners serve: `PanelAuth`, `PanelBridge`, `MediaBridge`. |
| `Sources/OpenBeosound/Media` | Test sounds (tones computed in the app and speech rendered with macOS `say`) and the full panel's speech clips (rendered with `say` too), written as WAV. |
| `Sources/OpenBeosound/Update`, `Uninstall` | The updater and the uninstaller. |
| `Sources/OpenBeosound/Control`, `Panel`, `Settings`, `UI` | Views and windows. |
| `Sources/OpenBeosound/Support` | Logging, time formatting, request registry, detection of a blocked Local Network permission. |
| `Tests/OpenBeosoundTests` | Unit tests (Swift Testing). |
| `web/` | The full panel: `index.html`, `css/`, `js/` (plain scripts loaded in order), bundled fonts. |
| `Resources/` | App and menu bar icons. |
| `scripts/` | Build, test (with the check of the full panel's scripts), UI check, README pictures, release, SDK choice, icon generator, release signing key tool. |

## Conventions

The rules for changes are in [../CONTRIBUTING.md](../CONTRIBUTING.md).

# The Mozart API on Beolab 8

What OpenBeosound uses, and what we learned about the speakers' local API by reading the public
specification and by testing against real Beolab 8 speakers (firmware 6.3). It is meant for anyone
building on these speakers, not only for this app.

Bang & Olufsen publishes the specification of the **Mozart Open API** at
[bang-olufsen/mozart-open-api](https://github.com/bang-olufsen/mozart-open-api) (OpenAPI 3, MIT). Their own
[Home Assistant integration](https://github.com/bang-olufsen/bang_olufsen-hacs) is a good reference client.
Everything marked *undocumented* below is not in that specification; it may change with any firmware update.

## Basics

- REST base: `http://<speaker>/api/v1`. Plain HTTP, no authentication, no CORS headers (`OPTIONS` answers 405),
  which is why a browser page cannot call it directly and the app relays the calls.
- Notifications: WebSocket at `ws://<speaker>:9339/` (no path). On connect it sends a snapshot: volume, sound
  settings, power state, role, source, playback state and metadata.
- Discovery: mDNS `_bangolufsen._tcp`, TXT keys `fn` (friendly name), `sn` (serial), `tn` (type number), `in`
  (item number). Many home networks do not pass multicast, so OpenBeosound sweeps the subnet for port 80
  instead and asks `GET beolink/self`. B&O network interfaces use the MAC prefix `00:09:A7`.
- After about 30 writes in quick succession the speaker answers `429 Throttled`.

## Cautions

These are real ways to get a speaker into trouble:

- A `PUT` with an empty object `{}` **applies defaults** for that group of settings.
- `PUT product/info/friendlyname` with a JSON string instead of `{"friendlyName": "…"}` erases the name, and the
  REST API can stop answering until the speaker is power-cycled. After power-up, set the name again at once.
- `DELETE setup/bluetooth/devices/<AA:BB:CC:DD:EE:FF>` really removes the pairing.
- Never probe `setup/factoryreset`, `softwareupdate/install` or `softwareupdate/start`.
- `PUT state/reboot` restarts the speaker at once; playback stops for about a minute.
- Unpairing a stereo pair has a required order (see below); doing it wrong leaves the secondary searching for its
  primary and absent from the network.

## Reading the current state

| Method | Path | Notes |
|---|---|---|
| GET | `state` | Everything at once: playback, source, volume, `soundSettings` (adjustments, room compensation, tone touch), power and system state. `systemState: booted` means start-up has finished. |
| GET | `sound/features` | Current values **and** ranges of bass, treble, directivity, tone touch and room compensation, under `standalone` or `multichannel`. The write-only adjustment routes below cannot be read; read here instead. |
| GET | `sound/settings`, `sound/settings/adjustments` | *Undocumented.* All adjustments, including `ambience`, `ecoMode`, `fadein`. |
| GET | `beolink/self` | Friendly name and JID. The serial number is the third dot-separated part of the JID. |
| GET | `product/info` | Serial, item and type numbers, MAC addresses, hardware revisions, firmware versions. |
| GET | `network`, `network/wired`, `network/wireless` | Addresses, SSID, BSSID, channel, RSSI, rates and counters. In `rxInfo` and `txInfo`, `bitrate` counts in steps of 100 kbit/s (`1300` is 130 Mbit/s) and `bytes` is a signed 32-bit number: negative past 2 GB, starting again at 4 GB. |
| GET | `state/microphones` | Microphone state and the physical microphone switch. |

## Sound

| Method | Path | Body | Notes |
|---|---|---|---|
| PUT | `sound/settings/adjustments/bass`, `…/treble` | `{"value": -6…6}` | Out of range → 400. |
| PUT | `sound/settings/adjustments/loudness` | `{"value": true}` | |
| PUT | `sound/settings/adjustments/directivity` | `{"value": "narrow"}` | `narrow` or `wide`. |
| PUT | `sound/settings/adjustments/fadein`, `ambience`, `balance`, `fader`, `compression` | `{"value": …}` | *Undocumented.* `compression` takes `false`, `"medium"` or `"maximum"`. |
| GET/PUT | `sound/settings/toneTouch` | `{"x": -1…1, "y": -1…1}` | *Undocumented.* **Beosonic**, set directly. Stored as 32-bit floats: compare with a tolerance. |
| GET/PUT | `sound/volume`, `sound/volume/level`, `sound/volume/mute`, `sound/volume/settings` | | Volume, mute, default and maximum volume. |

### Listening modes

| Method | Path | Notes |
|---|---|---|
| GET | `sound/listening-modes`, `…/active` | Ids 100–102 are standalone modes; 1–3 are modes for the multichannel (paired) role. |
| POST | `sound/listening-modes/{id}/activate` | Activates a mode. |
| POST | `sound/listening-modes` | *Undocumented.* Creates a mode from `{"name", "role", "features": {…}, "triggers": [{"powerLinkPreset": n}]}` → 201 with its `href`. |
| PUT | `sound/listening-modes/{id}` | *Undocumented.* Replaces a mode, including factory modes → 204. |
| DELETE | `sound/listening-modes/{id}` | *Undocumented.* → 204. |

A mode's `features.roomCompensation` is `{"value": ["@internal"]}` to apply the room correction or
`{"value": []}` to bypass it.

### Room compensation

- `PUT sound/settings/roomCompensation {"value": "simple"}` starts a measurement (*undocumented*). A body without
  `value` answers 400 "Use: simple"; `advanced` is refused on Beolab 8.
- It fails with `microphoneSwitchOff` while the microphone slide switch on the connection panel is off.
- In a pair, calibrate each speaker on its own: the secondary through the primary's proxy (below).
- `GET sound/settings/roomCompensation` reports the last run. A result of `done` with zero coefficients means
  no usable correction.

## Stereo pairs (SpeakerLink)

The pairing API is *undocumented*; it is what the B&O app uses.

| Method | Path | Notes |
|---|---|---|
| GET | `speakerlink/association` | `{"type": "standalone"|"stereo", "name", "primary": {"channel", "name"}, "secondary": {"channel", "serialNumber"}, "supported": […]}`. On a secondary: `{"type": "secondary"}`. |
| POST | `speakerlink/association` | On the future primary: `{"type": "stereo", "name": "…", "primary": {"channel": "left", "name": "Left"}, "secondary": {"channel": "right", "serialNumber": "<serial>"}}` → 202. Idempotent; unknown keys are ignored. `{"type": "standalone"}` dissolves the pair. |
| GET | `speakerlink/status` | `roleInfo` (role, channel, `clockSync`), the member speakers with their health and `baseUrl`. A secondary reports `"type": "standalone"` and no speakers. |
| GET/PUT | `speakerlink/role`, `speakerlink/channel` | Changing channels is refused while paired (409 "use the association API"). |

What happens when paired:

- About 20 s after the association, the secondary **leaves the home Wi-Fi** and joins an access point that the
  primary opens (`SpeakerLink-<serial>`, 2.4 GHz in our tests, addresses in 172.18.128.0/24).
- From then on the secondary is reachable only through the primary: `http://<primary>/proxy/<serial>/api/v1/…`.
- The link radio (band, channel, width) cannot be configured through the API.
- Unpairing, in this order: `PUT <primary>/proxy/<serial>/api/v1/speakerlink/role {"role": "none", "channel": "all"}`,
  wait 3–4 s, then `POST <primary>/api/v1/speakerlink/association {"type": "standalone"}`.
- Listening modes are **not** copied: activating a mode on the primary makes the secondary activate its own mode
  with the same `triggers.powerLinkPreset`. Keep both lists identical.
- Beosonic is **not** mirrored either; write it to both speakers.

## Playback, overlays and test sounds

| Method | Path | Notes |
|---|---|---|
| GET | `playback/state`, `playback/sources` | |
| POST | `playback/sources/active/{id}` | Bluetooth answers 400 "Source not playable" until a device is connected. |
| POST | `playback/command/{play|pause|stop|skip|prev}` | |
| POST | `playback/uri` | `{"location": "http://…"}`. In a pair, this is the path that routes left and right channels. |
| PUT | `playback/seek?position_ms=…` | |
| POST | `overlay/play` | `{"uri": {"location": "http://…/clip.wav"}, "volumeAbsolute": 0–100}` → 202. The speaker downloads the file itself. An overlay plays only on the speaker it was sent to. `{"textToSpeech": {…}}` is rendered by B&O online. |
| POST | `playback/preset/{1–4}/trigger` | Presets are configured in the B&O app (`GET setup/presets`; the secondary of a pair answers that with 500, an error from its net radio service). |
| POST | `remote/{id}/trigger` | Works only for menu items with an `actionList`. |

## Multiroom (Beolink)

Beolink plays the same audio on several products; it is not a stereo pair.
`POST beolink/expand/{jid}` adds a product to this speaker's session, `beolink/unexpand/{jid}` removes it,
`beolink/allstandby` sends every product to standby. `GET/PUT beolink/latency` takes `{"wiredMs", "wirelessMs"}`.

## Bluetooth

Only `GET setup/bluetooth/devices` and `DELETE setup/bluetooth/devices/<address>` exist (the address with colons).
There is no API to make the speaker discoverable.

## Other services on the speaker

| Port | What |
|---|---|
| 80 `/` | The built-in "Product Setup" web page (network, name, AirPlay password, software update). |
| 7000 | AirPlay 2. |
| 9339 | The notification WebSocket. |
| 49152 | UPnP/DLNA media renderer (`/description.xml`). |
| 8888 `/metrics` | An OpenTelemetry collector's own metrics; nothing about audio. |

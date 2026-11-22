<p align="center"><img src="Resources/Logo256.png" width="128" height="128" alt=""></p>

<h1 align="center">OpenBeosound</h1>

<p align="center">An open-source Mac app for Bang &amp; Olufsen Beolab 8 speakers.<br>
Every setting the speakers expose on your network, from the menu bar.</p>

---

OpenBeosound talks to your speakers directly over your home network, using the local API that Bang & Olufsen's
Mozart platform provides. No account, no cloud, no tracking. The only thing it contacts outside your network is
GitHub, for update checks, and only once you turn them on.

## Features

- **Menu bar control.** Volume, bass, treble, Beosonic, listening modes, directivity, loudness and playback,
  for a single speaker or a stereo pair, in a popover that opens from the menu bar or in a window of its own.
- **Every setting confirmed.** After each change the app reads the value back from the speaker, and shows
  *applied* only when the speaker reports it. Next and previous track have nothing to read back and say *sent*.
- **Stereo pairs.** A guided wizard plays a voice test on each speaker so you can say which one stands on the
  left, then pairs them. Unpair, swap sides, and keep listening modes identical on both speakers.
- **Link monitor.** Signal strength, round-trip time, failed transmissions and throughput of the wireless link
  between paired speakers, live.
- **Room compensation.** Start a calibration, see the measured, reference and correction curves, apply or bypass it per
  listening mode.
- **Finds your speakers.** Bonjour is not needed: the app sweeps your subnet and shows progress as it goes.
- **Full panel.** Every reading and control the API offers, including a raw API console for the curious.
- **Light and dark**, start at login, signed self-updates, and a complete uninstaller that shows exactly what it
  will remove.

## Requirements

- A Mac with Apple silicon and macOS 14 Sonoma or later.
- Beolab 8 speakers on the same network as the Mac, set up with the Bang & Olufsen app.

Other Mozart products (for example Beosound Balance, Level, Emerge and Theatre) use the same API. Basic
controls should work with them, but OpenBeosound has been tested only with Beolab 8, and features such as
stereo pairing are Beolab 8 specific. Reports from owners of other products are welcome.

## Install

1. Download `OpenBeosound-<version>.zip` from the [latest release](../../releases/latest), unzip it and move
   **OpenBeosound** to your Applications folder.
2. Open it. If macOS says it cannot verify the developer, open **System Settings › Privacy & Security** and click
   **Open Anyway** next to OpenBeosound.
3. When macOS asks whether OpenBeosound may find devices on your local network, click **Allow**. Without this
   permission the app cannot reach your speakers. You can change it later in
   **System Settings › Privacy & Security › Local Network**.

The app can check this repository's releases for updates. Automatic checks are off until you turn them on in
**Settings › Updates**; an update is installed only when you click Install, after its signature is verified.

## Build from source

You need the Xcode Command Line Tools (`xcode-select --install`); Xcode itself is optional.

```bash
git clone https://github.com/<owner>/OpenBeosound.git
cd OpenBeosound
scripts/build-app.sh          # builds .build/app/OpenBeosound.app
open .build/app/OpenBeosound.app
scripts/test.sh               # runs the unit tests
```

A locally built app has updates turned off. See [docs/architecture.md](docs/architecture.md) for how the app
is put together and [docs/releasing.md](docs/releasing.md) for publishing a release.

## Privacy and security

- The app talks only to devices on your local network, and to GitHub when it checks for updates. Automatic
  checks are off until you turn them on in Settings › Updates.
- Test sounds are generated on your Mac, speech with the voices built into macOS. Speakers download them from
  the app over your network; nothing goes to the cloud.
- The full panel is served on `127.0.0.1` only and refuses any request that does not come from the app's own
  window. Details in [docs/architecture.md](docs/architecture.md#security-model).
- The app keeps a log at `~/Library/Logs/OpenBeosound.log`, at most 1 MB. It holds your speakers' names and
  addresses and never leaves your Mac.

Found a security problem? Please see [SECURITY.md](SECURITY.md).

## The speaker API

[docs/mozart-api.md](docs/mozart-api.md) documents what we learned about the speakers' local API, including
endpoints that are not in Bang & Olufsen's published specification: stereo pairing, Beosonic, listening mode
editing and room compensation. It may be useful if you build something of your own.

## Contributing

Bug reports, testing on other products and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md).

## License and trademarks

OpenBeosound is released under the [MIT License](LICENSE). The bundled Caprasimo and Figtree typefaces are
under the SIL Open Font License (see `web/fonts/`).

OpenBeosound is an independent project. It is not affiliated with, endorsed by or sponsored by Bang & Olufsen.
Bang & Olufsen, B&O, Beosound, Beolab, Beolink, Beosonic and Mozart are trademarks of Bang & Olufsen A/S, used
here only to say which products this app works with.

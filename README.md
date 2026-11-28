<p align="center"><img src="Resources/Logo256.png" width="112" height="112" alt="OpenBeosound logo"></p>

<h1 align="center">OpenBeosound</h1>

<p align="center"><b>Bang &amp; Olufsen Beolab 8 speakers, from the Mac menu bar.</b><br>
Every setting the speakers expose on your network. No account, no cloud, no tracking.</p>

<p align="center">
  <img src="docs/images/badges/macos.svg" height="24" alt="macOS 14 or later">
  <img src="docs/images/badges/mac.svg" height="24" alt="Apple silicon">
  <img src="docs/images/badges/swift.svg" height="24" alt="Swift 6">
  <img src="docs/images/badges/dependencies.svg" height="24" alt="No third-party dependencies">
  <img src="docs/images/badges/cloud.svg" height="24" alt="No cloud">
  <a href="LICENSE"><img src="docs/images/badges/license.svg" height="24" alt="MIT License"></a>
</p>

<p align="center">
  <a href="../../releases/latest"><b>Download</b></a> ·
  <a href="#features">Features</a> ·
  <a href="#install">Install</a> ·
  <a href="#questions">Questions</a> ·
  <a href="#build-from-source">Build from source</a> ·
  <a href="docs/mozart-api.md">Speaker API notes</a> ·
  <a href="https://github.com/gf239/OpenBeosound/">Original repository</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-dark.png">
    <img src="docs/images/hero-light.png" width="830" alt="The full panel showing a stereo pair and its link monitor, with the menu bar popover in front of it">
  </picture>
</p>

---

OpenBeosound talks to your speakers directly over your home network, using the local API that Bang & Olufsen's
Mozart platform provides. The only thing it contacts outside your network is GitHub, for update checks, and
only once you turn them on.

## Features

<table>
<tr>
<td width="50%" valign="top"><b>Menu bar control</b><br>
Volume, bass, treble, Beosonic, listening modes, directivity, loudness and playback, for a single speaker or
a stereo pair, in a popover that opens from the menu bar or in a window of its own.</td>
<td width="50%" valign="top"><b>Every setting confirmed</b><br>
After each change the app reads the value back from the speaker, and shows <i>applied</i> only when the
speaker reports it. Next and previous track have nothing to read back and say <i>sent</i>.</td>
</tr>
<tr>
<td valign="top"><b>Stereo pairs</b><br>
A guided wizard plays a voice test on each speaker so you can say which one stands on the left, then pairs
them. Unpair, swap sides, and keep listening modes identical on both speakers.</td>
<td valign="top"><b>Link monitor</b><br>
Signal strength, round-trip time, failed transmissions and throughput of the wireless link between paired
speakers, live.</td>
</tr>
<tr>
<td valign="top"><b>Room compensation</b><br>
Start a calibration, see when it last ran and how it ended, apply or bypass the correction per listening
mode. Response curves are drawn for speakers that report them; the Beolab 8 speakers tested do not.</td>
<td valign="top"><b>Finds your speakers</b><br>
Bonjour is not needed: the app sweeps your subnet and shows progress as it goes.</td>
</tr>
<tr>
<td valign="top"><b>Full panel</b><br>
Every reading and control the API offers, including a raw API console for the curious.</td>
<td valign="top"><b>At home on a Mac</b><br>
Light and dark, start at login, signed self-updates, and a complete uninstaller that shows exactly what it
will remove.</td>
</tr>
</table>

## A closer look

<p align="center">
  <img src="docs/images/popover-light.png" width="340" alt="The menu bar popover in light appearance: a stereo pair with volume, bass, treble, Beosonic, directivity, loudness, listening modes, playback and speaker tests">
  &nbsp;
  <img src="docs/images/popover-dark.png" width="340" alt="The same popover in dark appearance">
</p>

<p align="center"><sub>The menu bar popover with a stereo pair, in light and dark.</sub></p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/panel-pair-dark.png">
    <img src="docs/images/panel-pair-light.png" width="830" alt="The stereo pair window of the full panel: both speakers, link quality, four live charts and the controls that act on both speakers">
  </picture>
</p>

<p align="center"><sub>A stereo pair in the full panel: the link between the speakers over the last two minutes, and the controls that act on both.</sub></p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/panel-scan-dark.png">
    <img src="docs/images/panel-scan-light.png" width="830" alt="Scan results in the full panel: a grid with one cell per address of the subnet, the speaker found marked in it">
  </picture>
</p>

<p align="center"><sub>A network scan: one cell per address. Addresses, serial numbers and the Wi-Fi name in these pictures are made up.</sub></p>

## Requirements

- A Mac with Apple silicon and macOS 14 Sonoma or later.
- Beolab 8 speakers on the same network as the Mac, set up with the Bang & Olufsen app.

| Product | Status |
| --- | --- |
| Beolab 8, single or as a stereo pair | Tested |
| Other Mozart products, for example Beosound Balance, Level, Emerge and Theatre | Not tested. They use the same API, so basic controls should work; features such as stereo pairing are Beolab 8 specific |

Reports from owners of other products are welcome.

## Install

1. Download `OpenBeosound-<version>.zip` from the [latest release](../../releases/latest), unzip it and move
   **OpenBeosound** to your Applications folder.
2. Open it. If macOS says it cannot verify the developer, open **System Settings › Privacy & Security** and click
   **Open Anyway** next to OpenBeosound.
3. When macOS asks whether OpenBeosound may find devices on your local network, click **Allow**. Without this
   permission the app cannot reach your speakers. You can change it later in
   **System Settings › Privacy & Security › Local Network**.

**Updates.** The app can check this repository's releases for updates. Automatic checks are off until you turn
them on in **Settings › Updates**; an update is installed only when you click Install, after its signature is
verified.

**Uninstall.** Open **Settings › About** and click **Remove OpenBeosound…**. You see every file with its size
before anything happens: the app, its settings, log, test sounds, panel data, caches and the login-item
registration.

## Questions

**The app finds no speakers.** Check that OpenBeosound is allowed under
**System Settings › Privacy & Security › Local Network**. If it is, add a speaker by its IP address in
**Settings › Speakers**, or give the network scan there the subnet your speakers are on (a /20 or smaller).

**Only one speaker of my stereo pair has an address.** That is how a pair works: the secondary speaker leaves
the Wi-Fi and is reached through its primary. The app finds it from the primary.

**Something looks wrong.** The log is at `~/Library/Logs/OpenBeosound.log`. Please
[open an issue](../../issues/new/choose) with the relevant lines, after removing addresses, serial numbers and
names.

## Build from source

You need the Xcode Command Line Tools (`xcode-select --install`); Xcode itself is optional.

```bash
git clone https://github.com/gf239/OpenBeosound.git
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

Related work:

- [bang-olufsen/mozart-open-api](https://github.com/bang-olufsen/mozart-open-api), Bang & Olufsen's published
  specification of the API.
- The [Bang & Olufsen integration](https://www.home-assistant.io/integrations/bang_olufsen) for Home Assistant.

## Contributing

Bug reports, testing on other products and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md).

## License and trademarks

OpenBeosound is released under the [MIT License](LICENSE). The bundled Caprasimo and Figtree typefaces are
under the SIL Open Font License (see `web/fonts/`).

OpenBeosound is an independent project. It is not affiliated with, endorsed by or sponsored by Bang & Olufsen.
Bang & Olufsen, B&O, Beosound, Beolab, Beolink, Beosonic and Mozart are trademarks of Bang & Olufsen A/S, used
here only to say which products this app works with.

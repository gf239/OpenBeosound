<p align="center"><img src="Resources/Logo256.png" width="112" height="112" alt="OpenBeosound logo"></p>

<h1 align="center">OpenBeosound</h1>

<p align="center"><b>Bang &amp; Olufsen Beolab 8 speakers, from the Mac menu bar.</b><br>
Volume, bass, treble, Beosonic, listening modes, playback, stereo pairing and room compensation over the
speakers' local API.<br>
No account, no cloud, no tracking. Not affiliated with Bang &amp; Olufsen.</p>

<p align="center">
  <a href="#requirements"><img src="docs/images/badges/macos.svg" height="24" alt="macOS 14 or later"></a>
  <a href="#requirements"><img src="docs/images/badges/mac.svg" height="24" alt="Apple silicon"></a>
  <a href="#build-from-source"><img src="docs/images/badges/swift.svg" height="24" alt="Swift 6"></a>
  <a href="CONTRIBUTING.md#working-on-the-code"><img src="docs/images/badges/dependencies.svg" height="24" alt="No third-party dependencies"></a>
  <a href="#privacy-and-security"><img src="docs/images/badges/cloud.svg" height="24" alt="No cloud"></a>
  <a href="LICENSE"><img src="docs/images/badges/license.svg" height="24" alt="MIT License"></a>
</p>

<p align="center">
  <a href="https://github.com/gf239/OpenBeosound/releases/latest"><b>Download</b></a> ·
  <a href="#features">Features</a> ·
  <a href="#install">Install</a> ·
  <a href="#troubleshooting">Troubleshooting</a> ·
  <a href="#privacy-and-security">Privacy</a> ·
  <a href="#build-from-source">Build from source</a> ·
  <a href="docs/mozart-api.md">Speaker API notes</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/hero-dark.png">
    <img src="docs/images/hero-light.png" width="830" alt="The full panel showing a stereo pair and its link monitor, with the menu bar popover in front of it">
  </picture>
</p>

---

OpenBeosound talks to your speakers directly over your network, using the local API that Bang & Olufsen's
Mozart platform provides.

## Features

<table>
<tr>
<td width="50%" valign="top"><b>Menu bar control</b><br>
Volume, bass, treble, Beosonic, listening modes, directivity, loudness and playback, for a single speaker or
a stereo pair, in a popover that opens from the menu bar or in the Control window.</td>
<td width="50%" valign="top"><b>Confirmed settings</b><br>
After each change the app reads the value back from the speaker and shows "applied" only when the speaker
reports it. Commands with nothing to read back, such as next and previous track, show "sent".</td>
</tr>
<tr>
<td valign="top"><b>Stereo pairs</b><br>
A wizard, opened with <b>Pair speakers…</b> in the full panel, plays a voice test on each speaker so you can say
which one stands on the left, then pairs them. The app can also unpair them, swap sides and make listening modes
identical on both speakers.</td>
<td valign="top"><b>Link monitor</b><br>
Signal strength, failed transmissions and throughput of SpeakerLink (the wireless link between paired
speakers), and the round-trip time of a request through it, live.</td>
</tr>
<tr>
<td valign="top"><b>Room compensation</b><br>
Start a calibration, see when it last ran and how it ended, and apply or bypass the correction per listening
mode. Response curves are drawn for speakers that report them; the Beolab 8 speakers tested do not.</td>
<td valign="top"><b>Network scan</b><br>
The app sweeps your subnet for speakers and shows its progress. Bonjour is not needed.</td>
</tr>
<tr>
<td valign="top"><b>Full panel</b><br>
A card per speaker with tabs for sound, listening modes, pairing, Beolink, player, remote and system, and a
raw API console for any other request.</td>
<td valign="top"><b>macOS integration</b><br>
Light and dark, start at login, signature-checked updates and an uninstaller that lists everything it will
remove.</td>
</tr>
</table>

## Screenshots

<p align="center">
  <img src="docs/images/popover-light.png" width="340" align="top" vspace="3" alt="The menu bar popover in light appearance: a stereo pair with volume, bass, treble, Beosonic, directivity, loudness, listening modes, playback and speaker tests">
  &nbsp;
  <img src="docs/images/popover-dark.png" width="340" align="top" vspace="3" alt="The same popover in dark appearance">
</p>

<p align="center"><sub>The menu bar popover with a stereo pair, in light and dark.</sub></p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/panel-pair-dark.png">
    <img src="docs/images/panel-pair-light.png" width="830" alt="The stereo pair window of the full panel: both speakers, link quality, four live charts and the controls that act on both speakers">
  </picture>
</p>

<p align="center"><sub>A stereo pair in the full panel: the link between the speakers over the last two minutes,
and the controls that act on both.</sub></p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/panel-scan-dark.png">
    <img src="docs/images/panel-scan-light.png" width="830" alt="Scan results in the full panel: a grid with one cell per address the scan probes, the speaker found marked in it">
  </picture>
</p>

<p align="center"><sub>A network scan: one cell per address it probes.</sub></p>

<p align="center"><sub>Addresses, serial numbers and the Wi-Fi name in the pictures on this page are not the
real ones.</sub></p>

## Requirements

- A Mac with Apple silicon and macOS 14 Sonoma or later.
- Beolab 8 speakers on the same network as the Mac, set up with the Bang & Olufsen app.

| Product | Status |
| --- | --- |
| Beolab 8, single or as a stereo pair | Tested with firmware 6.3 |
| Other Mozart products, for example Beosound Balance, Level, Emerge and Theatre | Not tested |

Other Mozart products use the same API. If you try one, please
[report what works](https://github.com/gf239/OpenBeosound/issues/new/choose).

The menu bar controls act on one speaker or one stereo pair. If more are saved, they act on one that answers,
and prefer a stereo pair to a single speaker. The popover lists the other speakers under the speaker tiles; its
controls do not reach them. The full panel has a card for each speaker in its own list, which starts as a copy
of the speakers saved in the app.

## Install

1. Download `OpenBeosound-<version>.zip` from the
   [latest release](https://github.com/gf239/OpenBeosound/releases/latest), not GitHub's **Source code (zip)**,
   which downloads under the same name. Unzip it and move **OpenBeosound** to your Applications folder so that
   it can update itself. On a standard account, use the Applications folder in your home folder, and create it
   if it is not there.
2. Open it. macOS blocks the first launch, because the app is not notarised by Apple. Close the warning
   without moving the app to the Trash. Open **System Settings › Privacy & Security**, scroll down to
   **Security**, click **Open Anyway** next to OpenBeosound and confirm. The button is there for about an hour
   after the blocked launch. You do this again for each new version downloaded from the release page; updates
   installed from the app do not need it.
3. On macOS 15 or later, macOS asks whether OpenBeosound may find devices on your local network. Click
   **Allow**: without this permission the app cannot reach your speakers. You can change it later in
   **System Settings › Privacy & Security › Local Network**.
4. If the macOS firewall is on, it may ask whether you want OpenBeosound to accept incoming network
   connections. Click **Allow**: the speakers fetch the test sounds from the Mac.
5. Click the OpenBeosound icon in the menu bar to open the popover; its **Full panel** button opens the full
   panel. Right-click the icon for its menu, which has **Control window**, **Full panel**, **Settings…** and
   **Quit OpenBeosound**. By default the app has no Dock icon and opens no window at launch;
   **Settings › General** changes both. On its first launch the app scans your subnet. If it finds one speaker
   or one stereo pair, it saves it; if it finds more, click **Add** next to yours in **Settings › Speakers**. On
   macOS 15 or later this scan can run before you allow local network access and find nothing. The app then
   scans once more when you open the popover.

**Updates.** Updates come from the project's GitHub releases. In **Settings › Updates**, choose **Daily** or
**Weekly** for automatic checks, or click **Check now**. An update is installed only when you click its button,
for example **Install 1.1.0 and restart**, after its signature is verified. On macOS 15 or later, macOS may then
ask again for local network access, because the app's code signature changes with every release. Click
**Allow**.

**Uninstall.** Click **Remove OpenBeosound…** in **Settings › About**. The app first lists what it will remove,
with sizes: itself, its settings, log, test sounds, speech clips, panel data, caches, cookies, saved window
state and the login-item registration. It moves itself to the Trash unless you choose **Delete it permanently**;
the rest is deleted. If the app cannot remove itself, for example because you cannot write to its folder, it
says so: drag it to the Trash yourself. Dragging the app to the Trash instead leaves the rest behind.

## Troubleshooting

**The app finds no speakers.** On macOS 15 or later, first check that OpenBeosound is allowed under
**System Settings › Privacy & Security › Local Network**. Then open **Settings › Speakers** and click
**Scan network**; if it does not save a speaker on its own, click **Add** next to yours. If your speakers are on
a different subnet from the Mac, enter that subnet under **Network scan** (a /20 or smaller) before you scan, or
add a speaker by its address under **Add by address**.

**The menu bar icon is missing.** macOS hides menu bar icons that do not fit, for example next to the camera
housing of a MacBook. On macOS 26 or later, also check that OpenBeosound is turned on under
**System Settings › Menu Bar › Allow in the Menu Bar**. Open OpenBeosound again from the Applications folder:
with no window open, this shows the Control window, or the full panel if that opens at launch. To get a Dock
icon, turn off **Hide the Dock icon** in **Settings › General**.

**Only one speaker of a stereo pair has an address.** That is how a pair works: the secondary speaker leaves
the Wi-Fi and is reached through its primary. The app finds it from the primary. An address saved for the
secondary before it paired is kept until a scan finds another speaker there, and used again once the pair is
undone or its primary is forgotten.

**A speaker test says the speaker did not fetch the clip.** The speakers fetch test sounds from the Mac, on
port 8790 unless you changed it in **Settings › Sound tests**. If the macOS firewall is on, allow incoming
connections for OpenBeosound under **System Settings › Network › Firewall › Options…**.

**A speaker shows OFFLINE.** Check that it is switched on. A single speaker or the primary of a pair may have
a new address: open **Settings › Speakers** and click **Scan network**, which moves a saved speaker it
recognises at a new address. If the old address is still listed, click **Add** next to the new one, then
**Forget** next to the old one. The full panel keeps its own list: add the new address there and click
**Forget** on the old card.

**Something else looks wrong.** The log is at `~/Library/Logs/OpenBeosound.log` (in Finder, choose
**Go › Go to Folder…** and paste the path). Please
[open an issue](https://github.com/gf239/OpenBeosound/issues/new/choose) with the relevant lines, after
removing addresses, serial numbers and names.

## Privacy and security

- The app talks only to devices on your local network, and to GitHub when it checks for or downloads an
  update. Automatic checks are off by default.
- Until a speaker is saved or forgotten, the app scans the Mac's subnet, or the one entered under
  **Network scan**, at each launch. If that scan ends without finding a speaker, the app scans once more the
  next time you open the popover or the Control window, unless you stopped that scan or clicked
  **Scan network** in **Settings › Speakers** since. It tries port 80 on every address, up to 4,094 of them, and
  asks each device that answers whether it is a Bang & Olufsen speaker. It saves what it finds on its own only
  when that is one speaker or one stereo pair, which on a shared network can be someone else's. Remove it with
  **Forget** in **Settings › Speakers**, and in the full panel with **Forget** on its card; a later
  **Scan network** only lists it.
- The app changes a speaker setting only when you use a control. In the full panel, restarting, renaming and
  unpairing a speaker ask first, and so does every write from the raw API console.
- Test sounds are generated on your Mac; the spoken ones use the voices built into macOS, as does
  **Speak / overlay** in the full panel. The app keeps the 100 most recently used speech clips it makes there
  and deletes those not used for a week each time it starts. So that the speakers can fetch these sound files,
  the app listens on all of the Mac's network interfaces, on port 8790 unless you changed it in
  **Settings › Sound tests**, and serves nothing else.
- The full panel is a web page that the app serves on this Mac only (`127.0.0.1`). It refuses any request that
  does not come from the app's own window. See [docs/architecture.md](docs/architecture.md#security-model).
- The app keeps a log at `~/Library/Logs/OpenBeosound.log`, up to about 1 MB. It holds the Mac's address on your
  network, your speakers' names, addresses and serial numbers, and where the app is when an update runs into a
  problem. It never leaves your Mac.

To report a security problem, see [SECURITY.md](SECURITY.md).

## Build from source

You need the Xcode Command Line Tools with Swift 6 or later (`xcode-select --install`); Xcode itself is
optional.

```bash
git clone https://github.com/gf239/OpenBeosound.git
cd OpenBeosound
scripts/build-app.sh
open .build/app/OpenBeosound.app
scripts/test.sh
```

`scripts/build-app.sh` builds `.build/app/OpenBeosound.app`; the first build takes a few minutes.
`scripts/test.sh` runs the unit tests and checks the full panel's scripts. A locally built app has updates
turned off. See [docs/architecture.md](docs/architecture.md) for how the app is put together and
[docs/releasing.md](docs/releasing.md) for publishing a release.

## The speaker API

[docs/mozart-api.md](docs/mozart-api.md) documents the speakers' local API, including routes that are not in
[Bang & Olufsen's published specification](https://github.com/bang-olufsen/mozart-open-api): stereo
pairing, Beosonic, listening mode editing and room compensation.

Related work: the [Bang & Olufsen integration](https://www.home-assistant.io/integrations/bang_olufsen) for
Home Assistant.

## Contributing

Bug reports and pull requests are welcome at
[github.com/gf239/OpenBeosound](https://github.com/gf239/OpenBeosound/). See [CONTRIBUTING.md](CONTRIBUTING.md).

## License and trademarks

OpenBeosound is released under the [MIT License](LICENSE). The bundled Caprasimo and Figtree fonts are under
the [SIL Open Font License 1.1](web/fonts/).

OpenBeosound is an independent project. It is not affiliated with, endorsed by or sponsored by Bang & Olufsen.
Bang & Olufsen, B&O, Beosound, Beolab, Beolink, Beosonic and Mozart are trademarks of Bang & Olufsen A/S.
These and other Bang & Olufsen names are used here only to say which products this app works with.

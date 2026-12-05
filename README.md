<p align="center"><img src="Resources/Logo256.png" width="112" height="112" alt="OpenBeosound logo"></p>

<h1 align="center">OpenBeosound</h1>

<p align="center"><b>Bang &amp; Olufsen Beolab 8 speakers, from the Mac menu bar.</b><br>
Sound, playback, stereo pairing and room compensation, over the speakers' local API.<br>
No account, no cloud, no tracking.<br>
Not affiliated with Bang &amp; Olufsen.</p>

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

## Features

- **Menu bar control.** Volume, bass, treble, Beosonic, listening modes, directivity, loudness and playback.
  For one speaker or a stereo pair.
- **Confirmed settings.** A change shows "applied" only after the speaker reports the new value.
- **Stereo pairs.** A wizard pairs two speakers. It plays a voice test on each one, so you can say which is on
  the left. The app can also unpair, swap sides and match listening modes.
- **Link monitor.** Live quality of SpeakerLink, the wireless link between paired speakers. It shows signal,
  failed transmissions, throughput and round-trip time.
- **Room compensation.** Start a calibration, see when it last ran and how it ended. Apply or bypass the
  correction per listening mode.
- **Network scan.** Finds your speakers on your subnet. No Bonjour needed.
- **Full panel.** A card per speaker, with tabs for sound, listening modes, pairing, Beolink, player, remote
  and system. Plus a raw API console.
- **macOS integration.** Light and dark, start at login, signature-checked updates, a full uninstaller.

## Requirements

- A Mac with Apple silicon and macOS 14 Sonoma or later.
- Beolab 8 speakers on the same network, set up with the Bang & Olufsen app.

| Product | Status |
| --- | --- |
| Beolab 8, single or as a stereo pair | Tested with firmware 6.3 |
| Other Mozart products, for example Beosound Balance, Level, Emerge and Theatre | Not tested |

Mozart is Bang & Olufsen's speaker platform. Its products use the same API. Tried one?
[Report what works](https://github.com/gf239/OpenBeosound/issues/new/choose).

## Install

1. Download `OpenBeosound-<version>.zip` from the
   [latest release](https://github.com/gf239/OpenBeosound/releases/latest).
   Not GitHub's **Source code (zip)**. That file has the same name.
2. Unzip it. Move **OpenBeosound** to your Applications folder, so it can update itself.
3. Open it. macOS blocks it, because the app is not notarised by Apple.
   Close the warning. Do not move the app to the Trash.
4. Open **System Settings › Privacy & Security**. Under **Security**, click **Open Anyway** next to
   OpenBeosound, and confirm.
5. On macOS 15 or later, macOS asks if the app may find devices on your local network. Click **Allow**.
   Without this permission, the app cannot reach your speakers.
6. If the macOS firewall is on, it may ask about incoming connections. Click **Allow**.
   The speakers fetch test sounds from the Mac.

<details>
<summary>Install details</summary>

- On a standard account, use the Applications folder in your home folder. Create it if it is not there.
- **Open Anyway** stays for about an hour after the blocked launch.
- Each version downloaded from the release page needs **Open Anyway** again. Updates installed from the app
  do not.

</details>

## First start

- The app scans your network for speakers.
- If it finds one speaker or one stereo pair, it saves it.
  Found more? Click **Add** next to yours in **Settings › Speakers**.
- Click the menu bar icon to open the popover. Its **Full panel** button opens the full panel.
- Right-click the icon for **Control window**, **Full panel**, **Settings…** and **Quit OpenBeosound**.
- By default there is no Dock icon and no window at launch. **Settings › General** changes both.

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

<p align="center"><sub>A stereo pair in the full panel: link quality over the last two minutes, and controls for
both speakers.</sub></p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/panel-scan-dark.png">
    <img src="docs/images/panel-scan-light.png" width="830" alt="Scan results in the full panel: a grid with one cell per address the scan probes, the speaker found marked in it">
  </picture>
</p>

<p align="center"><sub>A network scan: one cell per address it probes.</sub></p>

<p align="center"><sub>Addresses, serial numbers and the Wi-Fi name in these pictures are made up.</sub></p>

## Updates

- In **Settings › Updates**, choose **Daily** or **Weekly** automatic checks, or click **Check now**.
- An update installs only when you click its button. The app verifies its signature first.
- On macOS 15 or later, macOS may ask again for local network access. Click **Allow**.

## Uninstall

- Click **Remove OpenBeosound…** in **Settings › About**.
- The app first lists everything it will remove, with sizes. Nothing is removed until you confirm.
- Dragging the app to the Trash leaves its other files behind.

<details>
<summary>What it removes</summary>

- The app, its settings, log, test sounds, speech clips, panel data, caches, cookies, saved window state and
  the login-item registration.
- The app goes to the Trash, unless you choose **Delete it permanently**. The rest is deleted.
- Sometimes the app cannot remove itself, for example if you cannot write to its folder. Then it says so.
  Drag it to the Trash yourself.

</details>

## Several speakers

- The menu bar controls act on one speaker or one stereo pair.
- If more are saved, they act on one that answers. They prefer a stereo pair.
- The popover lists the other speakers under the speaker tiles. Its controls do not reach them.
- The full panel has a card for each speaker. Its list starts as a copy of the speakers saved in the app.

## Troubleshooting

<details>
<summary><b>The app finds no speakers</b></summary>

- On macOS 15 or later, check that OpenBeosound is on under
  **System Settings › Privacy & Security › Local Network**.
- The first scan can run before you allow this. It then finds nothing. The app scans once more when you open
  the popover.
- Open **Settings › Speakers** and click **Scan network**. If it does not save a speaker, click **Add** next
  to yours.
- Speakers on another subnet? Enter that subnet under **Network scan**, then scan. It can be a /20 or smaller.
  Or add a speaker under **Add by address**.

</details>

<details>
<summary><b>The menu bar icon is missing</b></summary>

- macOS hides menu bar icons that do not fit, for example next to the camera housing of a MacBook.
- On macOS 26 or later, check that OpenBeosound is on under
  **System Settings › Menu Bar › Allow in the Menu Bar**.
- Open OpenBeosound again from the Applications folder. With no window open, this shows the Control window.
  If the full panel opens at launch, it shows that instead.
- For a Dock icon, turn off **Hide the Dock icon** in **Settings › General**.

</details>

<details>
<summary><b>Only one speaker of a stereo pair has an address</b></summary>

- That is normal. The secondary speaker leaves the Wi-Fi. It is reached through its primary. The app finds
  it there.
- The app keeps the secondary's address from before pairing. It drops it only when a scan finds another
  speaker there. The address is used again once the pair is undone or its primary is forgotten.

</details>

<details>
<summary><b>A speaker test says the speaker did not fetch the clip</b></summary>

- The speakers fetch test sounds from the Mac, on port 8790. **Settings › Sound tests** changes the port.
- If the macOS firewall is on, allow incoming connections for OpenBeosound under
  **System Settings › Network › Firewall › Options…**.

</details>

<details>
<summary><b>A speaker shows OFFLINE</b></summary>

1. Check that it is switched on.
2. A single speaker or the primary of a pair may have a new address. Open **Settings › Speakers** and click
   **Scan network**. It moves a saved speaker it recognises to its new address.
3. Old address still listed? Click **Add** next to the new one, then **Forget** next to the old one.
4. The full panel keeps its own list. Add the new address there, and click **Forget** on the old card.

</details>

<details>
<summary><b>Something else looks wrong</b></summary>

- The log is at `~/Library/Logs/OpenBeosound.log`. In Finder, choose **Go › Go to Folder…** and paste the path.
- [Open an issue](https://github.com/gf239/OpenBeosound/issues/new/choose) with the relevant lines. Remove
  addresses, serial numbers and names first.

</details>

## Privacy and security

- The app talks only to devices on your local network, and to GitHub for updates. Automatic update checks
  are off by default.
- It changes a speaker setting only when you use a control. In the full panel, these ask first: restart,
  rename, unpair and every raw API write.
- Until a speaker is saved or forgotten, it scans your subnet at launch.
- On a shared network it may save someone else's speaker. Remove it with **Forget** in **Settings › Speakers**.
- It serves test sounds and speech clips to the speakers. For this it listens on all network interfaces, on
  port 8790 by default. It serves nothing else.
- The full panel is a web page served on this Mac only (`127.0.0.1`). It answers only the app's own window.
  See [docs/architecture.md](docs/architecture.md#security-model).
- The log stays on your Mac.

To report a security problem, see [SECURITY.md](SECURITY.md).

<details>
<summary>Details</summary>

**Network scan**

- The app scans at launch until a speaker is saved or forgotten.
- It scans the Mac's subnet, or the one entered under **Network scan**.
- It tries port 80 on every address, up to 4,094 of them. It asks each device that answers whether it is a
  Bang & Olufsen speaker.
- It saves on its own only if it finds one speaker or one stereo pair.
- If the launch scan finds nothing, the app scans once more. This happens the next time you open the popover
  or the Control window.
- It skips this if you stopped the launch scan or clicked **Scan network** since then.
- In the full panel, remove a speaker with **Forget** on its card.
- After **Forget**, **Scan network** still lists the speaker but does not save it.

**Sounds**

- Test sounds are generated on your Mac. Spoken ones use the voices built into macOS.
  So does **Speak / overlay** in the full panel.
- For **Speak / overlay**, the app keeps the 100 most recently used speech clips.
- At each start it deletes those not used for a week.
- **Settings › Sound tests** changes the port.

**Log**

- `~/Library/Logs/OpenBeosound.log`, up to about 1 MB.
- It holds the Mac's address on your network, and your speakers' names, addresses and serial numbers.
- If an update runs into a problem, it also holds where the app is on disk.

</details>

## Build from source

You need the Xcode Command Line Tools with Swift 6 or later (`xcode-select --install`). Xcode is optional.

```bash
git clone https://github.com/gf239/OpenBeosound.git
cd OpenBeosound
scripts/build-app.sh
open .build/app/OpenBeosound.app
scripts/test.sh
```

- `scripts/build-app.sh` builds `.build/app/OpenBeosound.app`. The first build takes a few minutes.
- `scripts/test.sh` runs the unit tests and checks the full panel's scripts.
- A locally built app has updates turned off.
- How the app is put together: [docs/architecture.md](docs/architecture.md).

## The speaker API

[docs/mozart-api.md](docs/mozart-api.md) documents the speakers' local API. It includes routes that are not in
[Bang & Olufsen's published specification](https://github.com/bang-olufsen/mozart-open-api). They cover
stereo pairing, Beosonic, listening mode editing and room compensation.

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

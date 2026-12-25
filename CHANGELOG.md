# Release notes

Newest first. The app shows this file in **Settings › About**.

## 1.0.2 — unreleased
### Features
- Retry. When a sound setting reaches only one speaker of a stereo pair, a button next to its badge sends it again.
- When macOS blocks local network access, a scan that finds nothing says so.

### Fixes
- Sync to secondary reads both mode lists first. It no longer offers to delete the secondary's modes when the primary's list could not be read.
- Changing a control twice in the stereo pair window no longer says "failed", nor leaves the two speakers on different values.
- The full panel loads a speaker again after an outage, also when its first request fails. Its live updates come back.
- Opening the popover, or Refresh now, reads the pair's sides, the link grade and the listening mode at once.
- One unanswered request no longer shows the pair's link as DOWN.
- When another speaker takes over the controls, they no longer show the last speaker's pending values.
- The controls are dimmed while no speaker answers. A value the speaker never reported shows as "–", not 0.
- A slider with the keyboard focus in the full panel follows the speaker.
- An empty Beosonic field is no longer written as 0.
- Mute in the stereo pair window shows its result and whether it is on.
- Forgetting a pair's primary shows the card of its old secondary again.
- A right-click on a Beosonic pad no longer changes it.
- Test sounds can be regenerated after an uninstall was started and not finished.
- The popover grows when a pair's second speaker appears.
- Settings opens on the current Space.
- VoiceOver reads which side a speaker is on, and the menu bar icon has a name.

## 1.0.1 — 2026-12-05
### Fixes
- A slow reading from a speaker no longer replaces a newer one. For example, a stereo pair no longer comes back after Unpair.
- The stereo pair window's Beosonic dot keeps its place when the window is drawn anew.
- A button that becomes unavailable while it has the keyboard focus keeps the focus.
- Presets, scenes, the remote menu and source chips keep the keyboard focus when a speaker reloads.
- Listening-mode chips and Beolink peer chips keep the keyboard focus when they change.
- The keyboard focus is no longer lost when a chip leaves the Hidden strip, or when a card hides because its speaker joined a stereo pair.

## 1.0.0 — 2026-12-04
### Features
- Menu bar control. Volume, bass, treble, Beosonic, listening modes, directivity, loudness and playback. For one speaker or a stereo pair.
- Confirmed settings. A change shows "applied" only after the speaker reports the new value.
- Stereo pairs. A wizard pairs two speakers. It plays a voice test on each one, so you can say which is on the left. The app can also unpair, swap sides and match listening modes.
- Link monitor. Live quality of SpeakerLink, the wireless link between paired speakers. It shows signal, failed transmissions, throughput and round-trip time.
- Room compensation. Start a calibration, see when it last ran and how it ended. Apply or bypass the correction per listening mode.
- Network scan. Finds your speakers on your subnet. No Bonjour needed.
- Full panel. A card per speaker, with tabs for sound, listening modes, pairing, Beolink, player, remote and system. Plus a raw API console.
- Test sounds and speech. Made on the Mac, played by the speakers. Nothing goes to the cloud.
- macOS integration. Light and dark, start at login, times in local time or UTC.
- Contrast. Text and controls meet WCAG 2.1 AA, in light and in dark.
- Updates. From the project's GitHub releases. An update installs only when you click its button. The app verifies its signature first.
- Uninstaller. Lists everything it will remove. Nothing is removed until you confirm.

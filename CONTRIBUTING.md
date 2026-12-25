# Contributing

## Reporting a problem

[Open an issue](https://github.com/gf239/OpenBeosound/issues/new/choose) with the **Bug report** template, or
**Report on another product** for a product other than Beolab 8. Report security problems as
[SECURITY.md](SECURITY.md) describes.

## Working on the code

- Read [docs/architecture.md](docs/architecture.md) first.
- No third-party dependencies. The app uses only Apple frameworks and its own code.
- The full panel loads nothing from the internet.
- Set event handlers in `web/js`. The page's Content-Security-Policy ignores handlers in the markup, such as
  `onclick="…"`.
- Every setting written to a speaker is read back before the UI says "applied". A command with nothing to read
  back, such as next or previous track, says "sent".
- Left is shown on the left and right on the right, whatever order the speakers were added in.
- Write British English in the UI and in the docs, for example "Behaviour" and "Minimise". Keep sentences
  short and plain. Write "for example", never "e.g.". Use no serial comma in simple lists.
- Use the app's terms: speaker, stereo pair, primary and secondary, full panel, popover, Control window,
  listening mode, room compensation, Beosonic, Wi-Fi, address, update feed, network scan, test sounds. Call the
  wireless link between paired speakers SpeakerLink.
- Add tests for logic that can be tested without a speaker (`Tests/OpenBeosoundTests`).
- Experimenting against real speakers: read the cautions in [docs/mozart-api.md](docs/mozart-api.md#cautions)
  first. Some requests reset settings or make a speaker unreachable until it is power-cycled.

```bash
scripts/build-app.sh --debug
scripts/test.sh
```

- `scripts/build-app.sh --debug` builds the app into `.build/app/OpenBeosound.app`.
- `scripts/test.sh` runs the unit tests. Then it checks the full panel's scripts: their load order, what a few
  functions compute and that the markup holds no inline script.
- With speakers on the network, `scripts/ui-check.sh` also checks the UI. See [The UI check](#the-ui-check).

Use these scripts, not plain `swift build` or `swift test`. With the Command Line Tools alone, `swift test` does
not find Swift Testing's macros. `scripts/test.sh` tells it where they are.

In SwiftUI views, write `@ViewState` instead of `@State`. With the Command Line Tools alone, `@State` does not
compile against the macOS 27 SDK. `Sources/OpenBeosound/UI/ViewState.swift` says why.

### The UI check

`scripts/ui-check.sh` runs the debug build in check mode against your speakers. It writes a PNG of every window
and of every tab of a speaker card, with `report.json`, to `.build/ui-check/latest`. It also works over SSH on
a Mac nobody is logged in to. It only reads from speakers: while it runs, the app refuses every request that
would change one. The room compensation chart is drawn from made-up curves that never leave the page, because
not every speaker reports any.

`scripts/ui-check.sh --fresh` starts as a first launch. It erases OpenBeosound's settings and panel data on
this Mac. This includes the data of an installed copy.

A first launch saves a speaker only if the scan of this Mac's subnet finds one speaker that answers, or one
stereo pair. If it finds more, it saves none. The check then skips "speakers online", and the popover shows no
speaker.

The pictures and the report show addresses on your network, your speakers' names and serial numbers, your
Wi-Fi name, paired Bluetooth devices and what is playing, so look before you share them.

`scripts/ui-check.sh --pictures` also redraws the pictures the README shows, in `docs/images`. For those
pictures the check:

- waits until a stereo pair's link charts are full, which takes two minutes
- moves this Mac's subnet to `192.168.0.0`, and each address keeps its place in the subnet
- shows serial numbers, MAC addresses, the Wi-Fi name and Bluetooth device names as made-up ones
- shows times in UTC
- leaves out what is playing
- keeps speaker and pair names as they are

It fails if:

- the full panel still shows an address outside `192.168.x.x`, a MAC address, a serial number or a track
- the popover shows no speaker, or shows one by its address because its name is not known yet
- the scan finds no speaker that answers
- a stereo pair's link charts are still not full after 330 s
- the speakers change what they do while the pictures are taken

Leave the speakers alone until the check ends. Look at every picture before you commit it.

## Pull requests

- One change per pull request, with a short description of the problem it solves.
- User-visible changes get one line in `CHANGELOG.md` under the version marked `unreleased`, in `### Features`
  or `### Fixes`. Write it as plain text: the app shows the line as written, and a second line becomes a second
  entry.
- `scripts/test.sh` passes, and the app builds with `scripts/build-app.sh`.

By contributing you agree that your contribution is released under the MIT License.

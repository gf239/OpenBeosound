# Contributing

Thank you for helping. A few things keep this project easy to work on.

## Reporting a problem

Open an issue with your macOS version, the app version (Settings › Updates shows it), the speaker model and
firmware, and what you expected. The log at `~/Library/Logs/OpenBeosound.log` usually tells what went wrong;
remove anything private (addresses, serial numbers, names) before attaching it.

## Working on the code

```bash
scripts/build-app.sh --debug   # build the app
scripts/test.sh                # unit tests, then the panel scripts: load order, what some functions compute
scripts/ui-check.sh            # the whole app against your speakers: every window and card tab as PNG
```

`scripts/ui-check.sh` runs the development build in check mode and writes its pictures and `report.json` to
`.build/ui-check/latest`. It also works over SSH on a Mac nobody is logged in to. It only reads from speakers:
while it runs, the app refuses every request that would change one. The room compensation chart is drawn from
made-up curves that never leave the page, because not every speaker reports any. `--fresh` starts as a first
launch: it erases the settings and panel data of OpenBeosound on that Mac, an installed copy's included. The
pictures and the report show your speakers' names, addresses and serial numbers, so look before you share
them.

`scripts/ui-check.sh --pictures` also redraws the pictures the README shows, in `docs/images`. For those the
panel shows addresses, serial numbers, the Wi-Fi name and Bluetooth device names as made-up ones and times in
UTC, and what is playing is left out; the check fails if an address, a serial number or a track is left, or if
the speakers change what they do while the pictures are taken, so leave them alone for those minutes. Look at
every picture before you commit it.

- Read [docs/architecture.md](docs/architecture.md) first.
- No third-party dependencies. The app uses Apple frameworks and its own code only; the web panel loads
  nothing from the internet.
- Every setting written to a speaker is confirmed by reading it back before the UI says it was applied.
- All interface text is in English, short and plain.
- Add tests for logic that can be tested without a speaker (`Tests/OpenBeosoundTests`).
- Experimenting against real speakers: read the cautions in [docs/mozart-api.md](docs/mozart-api.md#cautions)
  first. Some requests reset settings or make a speaker unreachable until it is power-cycled.

## Pull requests

- One change per pull request, with a short description of the problem it solves.
- User-visible changes get a line in `CHANGELOG.md` under the next version, in `### Features` or `### Fixes`.
- `scripts/test.sh` passes, and the app builds with `scripts/build-app.sh`.

By contributing you agree that your contribution is released under the MIT License.

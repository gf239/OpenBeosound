# Contributing

Thank you for helping. A few things keep this project easy to work on.

## Reporting a problem

Open an issue with your macOS version, the app version (Settings › Updates shows it), the speaker model and
firmware, and what you expected. The log at `~/Library/Logs/OpenBeosound.log` usually tells what went wrong;
remove anything private (addresses, serial numbers, names) before attaching it.

## Working on the code

```bash
scripts/build-app.sh --debug   # build the app
scripts/test.sh                # unit tests, then the panel scripts load in page order
```

- Read [docs/architecture.md](docs/architecture.md) first.
- No third-party dependencies. The app uses Apple frameworks and its own code only; the web panel loads
  nothing from the internet.
- Every write to a speaker is confirmed by reading it back before the UI says it was applied.
- All interface text is in English, short and plain.
- Add tests for logic that can be tested without a speaker (`Tests/OpenBeosoundTests`).
- Experimenting against real speakers: read the cautions in [docs/mozart-api.md](docs/mozart-api.md#cautions)
  first. Some requests reset settings or make a speaker unreachable until it is power-cycled.

## Pull requests

- One change per pull request, with a short description of the problem it solves.
- User-visible changes get a line in `CHANGELOG.md` under the next version, in `### Features` or `### Fixes`.
- `scripts/test.sh` passes, and the app builds with `scripts/build-app.sh`.

By contributing you agree that your contribution is released under the MIT License.

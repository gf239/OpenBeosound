# Notes for AI coding assistants

Read [docs/architecture.md](docs/architecture.md) first; [CONTRIBUTING.md](CONTRIBUTING.md) has the rules that
apply to every change.

- Build and test with `scripts/build-app.sh --debug` and `scripts/test.sh`. Both work with the Command Line
  Tools alone. In SwiftUI views write `@ViewState`, not `@State`: those tools cannot compile `@State`.
- No third-party dependencies, in Swift or in `web/`.
- Never send requests to a real speaker to "see what happens": [docs/mozart-api.md](docs/mozart-api.md#cautions)
  lists requests that reset settings or make a speaker unreachable.
- Do not weaken `PanelAuth`, `SpeakerAPI.validate` or the update signature check; `Tests/` covers them.
- The full panel is plain scripts that share one global scope and load in the order listed in `web/index.html`.
  A top-level statement may only use names declared in the same or an earlier script; `scripts/test.sh` checks this.

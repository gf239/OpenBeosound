# Releasing

## Once: the signing key

Updates are accepted only when signed with the project's Ed25519 key.

```bash
mkdir -p ~/.openbeosound && swift scripts/release-key.swift generate ~/.openbeosound/release.key
```

The command prints the public key; the release script derives it from the private key every time, so nothing
needs to be copied by hand. Keep `release.key` out of the repository and back it up. Without it, installed
copies cannot be updated any more.

## Each release

1. Set the new version in `VERSION` and describe it in `CHANGELOG.md` under `## <version> — <date>`, with
   `### Features` and `### Fixes`.
2. If the interface changed, redraw the README's pictures with `scripts/ui-check.sh --pictures` (it needs
   speakers on the network and only reads from them) and look at each one.
3. Commit, and tag the commit `v<version>`.
4. Build:

   ```bash
   RELEASE_KEY=~/.openbeosound/release.key scripts/release.sh
   ```

   This builds the app with the update feed and public key built in, zips it, signs the zip and writes
   `appcast.json` into `.build/dist/`, which it empties first. The feed defaults to
   `https://github.com/<owner>/<repo>/releases/latest/download/appcast.json`, taken from the `origin` remote.
5. Create the GitHub release for the tag and attach both files from `.build/dist/`.

## Code signing

By default the app is signed ad hoc, so macOS asks the user to allow it on first launch. With an Apple
Developer ID, set `SIGN_IDENTITY="Developer ID Application: …"`, then notarize the zip with
`xcrun notarytool submit … --wait` before uploading. Do not staple: a zip cannot carry a ticket, and stapling
the app inside would change the archive after `release.sh` signed it for the updater. macOS fetches the ticket
online at first launch.

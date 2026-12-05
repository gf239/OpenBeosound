# Releasing

## Once: the signing key

Updates are accepted only when signed with the project's Ed25519 key.

```bash
mkdir -p ~/.openbeosound && swift scripts/release-key.swift generate ~/.openbeosound/release.key
```

The command prints the public key; the release script derives it from the private key every time, so nothing
needs to be copied by hand. Keep `release.key` out of the repository and back it up. Without it, installed
copies cannot be updated any more.

## Once: private vulnerability reporting

Turn on **Private vulnerability reporting** under **Settings › Advanced Security**. `SECURITY.md` links to its
report form. Open that link from a second GitHub account and check that it shows the form.

## Each release

1. Set the new version in `VERSION`.
   - In `CHANGELOG.md`, change the heading `## <version> — unreleased` to `## <version> — <date>`. Use today's
     date in UTC, as `YYYY-MM-DD`.
   - Check that each entry is one line of plain text under `### Features` or `### Fixes`. The app shows them as
     written.
   - Commit.
2. If the UI changed, redraw the README's pictures:
   - Commit everything first. Uncommitted changes add a `+` to the build stamp the pictures show.
   - Run `scripts/ui-check.sh --pictures`. It needs speakers on the network and only reads from them.
   - Look at each picture, then commit them.
   - Upload `docs/images/social-preview.png` under the repository's **Settings › General › Social preview**.
3. Tag the last commit: `git tag v<version>`.
4. Build:

   ```bash
   RELEASE_KEY=~/.openbeosound/release.key scripts/release.sh
   ```

   The script stops unless:

   - the Mac has Apple silicon
   - the working tree is clean
   - `HEAD` is tagged `v<version>`
   - the version's section in `CHANGELOG.md` has entries, and its heading no longer says `unreleased`

   Then it:

   1. runs `scripts/test.sh`
   2. builds the app with the URL of the update feed and the public key built in, and strips the binary's debug
      map, which names source and object paths on the build Mac
   3. zips the app
   4. empties `.build/dist/`, moves the zip there and signs it
   5. writes `appcast.json` there

   The release notes in `appcast.json` are the version's section of `CHANGELOG.md`.

   The update feed is `https://github.com/<owner>/<repo>/releases/latest/download/appcast.json`, with
   `<owner>/<repo>` taken from the `origin` remote; `UPDATE_FEED` overrides it. The script prints the feed. For
   this repository it is `https://github.com/gf239/OpenBeosound/releases/latest/download/appcast.json`.

   The build number is the commit count of `HEAD`. Installed copies take an update only when its build number
   is higher than their own. Build from a full clone of `main`, and do not rewrite its history once a release
   is out.
5. Push `main` and the tag: `git push origin main v<version>`. Then create the GitHub release for the tag.
   - Title: `OpenBeosound <version>`.
   - Description: the text below, then the version's section of `CHANGELOG.md`.

     ```markdown
     OpenBeosound needs a Mac with Apple silicon and macOS 14 or later.

     1. Download `OpenBeosound-<version>.zip` below. Not **Source code (zip)**.
     2. Follow the [Install](https://github.com/gf239/OpenBeosound/#install) steps.

     `appcast.json` is for the app's updater. You do not need it.
     ```

   - Files: `OpenBeosound-<version>.zip` and `appcast.json` from `.build/dist/`.
   - Publish it as the latest release, not as a draft or a pre-release. The README's **Download** link and the
     update feed use `releases/latest`, which skips drafts and pre-releases.
6. Add `## <next version> — unreleased` above the released version in `CHANGELOG.md`, then commit and push.
   Pull requests add their lines under it.
7. Update a copy of the previous release from **Settings › Updates** and check that it still reaches the
   speakers (see [Code signing](#code-signing)).

## Code signing

By default the app is signed ad hoc and is not notarised. This has two effects:

- macOS blocks the first launch until the user clicks **Open Anyway** in
  **System Settings › Privacy & Security**.
- macOS ties the Local Network permission to the code signature
  ([Apple's TN3179](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)).
  An ad hoc signature is different for every build. So after an update, macOS 15 or later may ask for local
  network access again.

With an Apple Developer ID, set `SIGN_IDENTITY="Developer ID Application: …"`, then notarise the zip with
`xcrun notarytool submit … --wait` before uploading. Do not staple. A zip cannot carry a ticket. Stapling
the app inside would change the archive after `release.sh` signed it for the updater. macOS fetches the ticket
online at first launch. A Developer ID signature carries the certificate holder's name and team ID;
`codesign -dvv` shows them on every copy.

## CI on the maintainer's Mac

Pushes to `main` and manual runs use the self-hosted runner `openbeosound-ci`. Pull requests run on GitHub's
runners. A pull request runs the workflow file from the pull request, so it can change that. Before you approve
the workflow run of a fork pull request, check that it changes nothing under `.github/`. If it does, do not
approve the run.

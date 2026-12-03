# Security

OpenBeosound runs two HTTP listeners, relays requests to devices on your network and updates itself. The panel
listener serves the full panel on `127.0.0.1`; the test-sound listener serves test sounds and speech clips to
your network.
Please report security problems privately through GitHub's
[private vulnerability reporting](https://github.com/gf239/OpenBeosound/security/advisories/new) rather than
in a public issue.

Include the app version, what an attacker needs (a web page in the user's browser, a device on the same network
or control of a server) and the steps to reproduce.

In scope, for example:

- Reaching the panel listener from a web page or another device.
- Running script in the full panel, for example with text that a device on the network sends.
- Making the panel listener's proxy reach an address outside the private and link-local IPv4 ranges, or a path
  that is not a speaker's `/api/v1/…`.
- Making the app hold more than its limits: 64 connections on each listener, 8 for one address on the
  test-sound listener, one unsent answer per connection and 8 MB of a device's answer, which must arrive within
  the timeout of its request.
- Reading files through the panel listener or the test-sound listener.
- Installing an update that is not signed with the release key.
- Making the uninstaller remove anything outside the app's own files.

See [docs/architecture.md](docs/architecture.md#security-model) for how the listeners and the updater are
protected.

The speakers' local API has no authentication; that is a property of the speakers, not of this app.

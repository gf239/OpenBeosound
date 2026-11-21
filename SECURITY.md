# Security

OpenBeosound runs a local web server, relays requests to devices on your network and updates itself, so security
problems matter. Please report them privately through GitHub's
[private vulnerability reporting](../../security/advisories/new) rather than in a public issue.

Useful to include: the version, what an attacker needs (a web page in the user's browser, a device on the same
network, control of a server), and the steps to reproduce.

In scope, for example: reaching the app's panel listener from a web page or another device; using the app to
send requests to hosts other than speakers; reading files through either listener; installing an update that is
not signed with the release key; the uninstaller removing anything outside the app's own files.

The speakers' own API has no authentication; that is a property of the speakers, not of this app.

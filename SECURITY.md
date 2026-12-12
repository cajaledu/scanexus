# Security

Please report security problems privately through GitHub: **Security → Report a vulnerability** on this repository. Don't open a public issue for them.

Scanexus runs locally. It doesn't send scans anywhere and has no accounts or telemetry. The optional `scanexus-cli serve` LAN server is off unless you start it. It uses plain HTTP with a password: the password and the scans are not encrypted on the way, so use it only on a network you trust (your own home or office network), never a public one.

Supported versions: the latest release.

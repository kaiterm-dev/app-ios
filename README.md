# KaiTerm for iPhone and iPad

KaiTerm is a native iPhone and iPad connection manager for SSH, SFTP, FTP, and MySQL/MariaDB. The app uses SwiftUI for its interface, SwiftTerm for terminal rendering, and KaiTerm's built-in libssh2 client for SSH and SFTP. It supports iOS and iPadOS 26.5 and later.

SFTP and FTP open in a file-transfer view. FTP uses TLS when the server offers it.

## Install

Build KaiTerm from this source with Xcode and install it on your own device with your Apple account. Desktop and Android downloads are in the [release repository](https://github.com/kaiterm-dev/KaiTerm/releases/latest).

On first launch, KaiTerm opens its home screen. Add a connection from New connection, then select it to connect. Settings and saved connections remain on the device. Sign in under Account & Data to use encrypted cloud sync, or use local backup, restore, and CSV import instead.

## Build

[BUILD.md](https://github.com/kaiterm-dev/app-ios/blob/master/BUILD.md) explains how to run and test the app from source.

## Features

### Connections and workspace

- Organize SSH, SFTP, FTP, and MySQL/MariaDB connections in searchable folders. Create saved clusters and reopen recent connections.
- Open remote SSH sessions and database sessions, and a local terminal with basic commands for the app's own files. Use terminal selection, the system clipboard, hardware keyboards, and accessible terminal controls.
- Verify SSH host keys and FTPS certificates. Configure proxy jumps, reusable secrets, keepalives, host failover, port probing, and connection-specific settings.
- Browse, upload, download, rename, delete, and change permissions on SFTP and FTP files.

### Actions and automation

- Save local, SSH, and SQL Actions in folders. Use template variables and run actions from a connection or terminal.
- Run Actions before and after connecting.
- Run Fleet Runbooks against selected connections or folders and review each host's result.
- Run local and SOCKS SSH tunnels while the app is open.
- Use connection-scoped AI assistance with supported providers and review commands before running them.

### Account and data

Sign in under Account & Data to sync your settings between devices. Local backup, restore, and CSV import work without an account.

## Security and privacy

- SSH, SFTP, FTP (FTPS), and MySQL over SSH check the server's host key or certificate. The host key checking setting is `ask`, `accept-new`, `strict`, or `off`.
- Secrets and the sync session are encrypted with a key stored in the Keychain. Cloud sync encrypts settings on the device before upload.

## License

KaiTerm for iPhone and iPad is free software under the [GNU General Public License version 3](https://github.com/kaiterm-dev/app-ios/blob/master/LICENSE). Included components keep their own licenses, listed in the [third-party notices](https://github.com/kaiterm-dev/app-ios/blob/master/THIRD-PARTY-NOTICES.md). The [KaiTerm name and logo](https://github.com/kaiterm-dev/app-desktop/blob/master/TRADEMARKS.md) are reserved.

Bug reports are welcome. See [Contributing](https://github.com/kaiterm-dev/app-desktop/blob/master/CONTRIBUTING.md) before opening an issue or reporting a vulnerability. The [changelog](CHANGELOG.md) lists what changed.

## Support

Questions and bug reports: [support@kaiterm.dev](mailto:support@kaiterm.dev).

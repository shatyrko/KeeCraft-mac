<p align="center">
  <img src=".github/assets/KeeWarden.png" alt="KeeWarden app icon" width="128" />
</p>

<h1 align="center">KeeWarden for Mac</h1>

<p align="center"><b>Works with KeePass databases. Not connected to Bitwarden or KeePass.</b></p>

KeeWarden is a password manager for the Mac. It keeps your logins, one-time codes, passkeys, SSH keys and notes in an encrypted [KeePass](https://keepass.info) file (`.kdbx`) that you store where you want. There is no account and no server.

It is a modified version of [KeeForge](https://github.com/KeeForge/KeeForge) 1.24.0, whose developers wrote most of it. KeeWarden is a separate project, not made or endorsed by them. For the original app, which also runs on iPhone and iPad, go to [KeeForge](https://github.com/KeeForge/KeeForge).

[KeeWarden for Linux](https://github.com/shatyrko/KeeWarden-linux) is a separate program that opens the same files. Both speak the same sync protocol; syncing one with the other is new and not well tested yet.

## What is different from KeeForge

[FORK.md](FORK.md) has the full list. The main points:

- **Sync between your own devices**, directly in the local network, also with KeeWarden on Linux.
- **Secure notes as formatted pages**, kept as Markdown, with export to Markdown and PDF.
- **YubiKey** challenge-response over USB.
- **Merging** of two copies of a database, field by field.
- **Import** from Proton Pass, Bitwarden, 1Password and any CSV file.
- **Password report**, favorites, entry types, color icons, Auto-Type and Large Type.

## Install

KeeWarden needs a Mac with Apple silicon and macOS 15 or later. Download `KeeWarden-mac.zip` from the [latest release](https://github.com/shatyrko/KeeWarden-mac/releases/latest).

The app is not signed by a registered Apple developer yet, so macOS blocks it at first. Try to open it once, then allow it in System Settings > Privacy & Security. For the same reason Touch ID unlock, system AutoFill, the browser extension link and saved WebDAV or FTP passwords do not work in this build.

There is no iPhone or iPad version of KeeWarden. Their code is still here because it is shared with KeeForge.

## Build

You need Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
cp BuildConfig.local.example.xcconfig BuildConfig.local.xcconfig
xcodegen generate --spec project-self-built.yml
xcodebuild build -project KeeForge.xcodeproj -scheme KeeForgeMac -configuration Release
```

Folders, targets and modules keep the name KeeForge, so that changes from there can be merged. [FORK.md](FORK.md) explains it.

## Privacy

KeeWarden has no analytics and sends no crash reports. It uses the network only for the servers and devices you connect, for website icons if you turn them on (from DuckDuckGo), and for the leaked-password check when you start it (Have I Been Pwned gets the first 5 characters of each password's SHA-1 hash, never a password).

## Problems

Report them [here](https://github.com/shatyrko/KeeWarden-mac/issues), not to the KeeForge developers. For a vulnerability see [SECURITY.md](SECURITY.md).

## Credits and license

- KeeWarden for Mac: Copyright © 2026 Oleksiy Shatyrko
- [KeeForge](https://github.com/KeeForge/KeeForge): Copyright © 2026 crazytan and the other [KeeForge contributors](https://github.com/KeeForge/KeeForge/graphs/contributors)

All credit for the original app goes to them. If you find it useful, consider supporting KeeForge.

KeeWarden for Mac is free software under the GNU General Public License, version 3, without any warranty. See [LICENSE](LICENSE). Settings > About > Acknowledgments lists the licenses of the libraries.

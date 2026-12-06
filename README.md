<p align="center">
  <img src="docs/images/icon.png" width="128" alt="FinderDroid icon">
</p>

<h1 align="center">FinderDroid</h1>

<p align="center">Your Android phone on the Mac, the way an iPhone works in Finder.</p>

---

macOS has no built-in way to manage an Android phone. FinderDroid fixes that. Plug the phone in and:

- **It shows up in Finder.** The phone appears in the sidebar under its own name (for example "Pixel 6a"), with a phone icon and an eject button. You can browse, open, copy, rename and delete files on its internal storage.
- **A device window opens.** It works like the iPhone page in Finder: model, storage, Android version, backups, options, media sync and a storage bar with a **Sync** button.
- **Music, movies and photos sync** both ways between Mac folders and the phone.
- **Backups.** Snapshots of the phone's storage are incremental, like Time Machine, and include the APKs of installed apps. You can restore a backup to the same phone or another one.
- **Updates install themselves** from GitHub Releases through [Sparkle](https://sparkle-project.org).
- **`adb` is built in.** You don't need Android Studio or Homebrew.

<p align="center">
  <img src="docs/images/finder-sidebar.svg" width="760" alt="Mockup: the phone in Finder's sidebar with an eject button">
</p>

> **Status:** the images above and below are mockups. The FSKit volume needs a paid Apple Developer team to sign it (see [Signing](#signing)). The rest already works and has been tested on a Pixel 6a: the device window, backups and the menu bar app.

## How it works

<p align="center">
  <img src="docs/images/architecture.svg" width="820" alt="Architecture: Finder, FSKit module, menu bar app, adb, Android phone">
</p>

FinderDroid has three parts:

| Part | What it does |
|---|---|
| **FinderDroid.app** | Runs in the menu bar. It starts the bundled `adb` and watches for phones. For each connected phone it mounts a volume, opens the device window and runs sync and backups. |
| **FinderDroidFS** | An [FSKit](https://developer.apple.com/documentation/fskit) module inside the app. Each phone becomes a volume in Finder with the phone's name, a phone icon and an eject button. It reads files in chunks, so a video starts playing without being copied first. Writes go to a local cache and are pushed to the phone when the file is closed. |
| **adb client** (`macos/Shared`) | Talks to the adb server over `127.0.0.1:5037` directly in Swift, using the host, `exec:` and `sync:` protocols. It doesn't parse `adb` command-line output. |

### What happens when a phone is connected

1. `adb` reports the new device, and the app reads its properties: model, Android version, storage and battery.
2. The app mounts the phone as `finderdroid://device?serial=…`. FSKit loads FinderDroidFS, and Finder shows the phone in the sidebar.
3. The device window opens. You can turn this off.
4. If **Automatically sync** is on, sync runs. If **Back up before syncing** is on, a backup runs first.
5. Pressing eject in Finder unmounts the volume. The phone stays unmounted until it is plugged in again or you press **Mount** in the menu.

### The device window

<p align="center">
  <img src="docs/images/device-window.svg" width="760" alt="Mockup of the device window">
</p>

| Tab | Contents |
|---|---|
| **General** | Software version and security patch. Backups: Back Up Now, Restore Backup…, Manage Backups…. Options. |
| **Music / Movies / Photos** | Pick a Mac folder and the direction of sync. |
| **Files** | Opens the phone in Finder. |
| **Info** | Hardware (chipset, RAM, screen, serial number), software and battery (level, health, temperature). |

The bar at the bottom shows how storage is used: Photos, Videos, Audio, Documents, and Apps & System. While a sync runs, it turns into a progress bar with a Stop button.

### Sync

| Pair | Direction | Phone folder |
|---|---|---|
| Music | Mac → phone | `Music` |
| Movies | Mac → phone | `Movies` |
| Photos to Mac | phone → Mac | `DCIM` |
| Photos to phone | Mac → phone | `Pictures/From Mac` |

- Sync copies files that are missing on the other side or have a different size.
- **Sync never deletes anything.**
- Files are pulled to a `.partial` file and renamed when complete, so an interrupted sync leaves no broken files behind.
- Android 11 and newer adds the new files to the Gallery and music apps automatically.

### Backups

- Backups are stored in `~/Library/Application Support/FinderDroid/Backups/<phone>/<date>`.
- Each backup is a full snapshot of the phone's storage. Files that haven't changed are hard links to the previous snapshot, so a new backup only takes up the space of what changed.
- The APKs of installed apps are saved too.
- `Android/data`, `Android/obb`, thumbnails and trash are skipped.

## Requirements

- **macOS 27** or newer. FSKit volume mounting needs it.
- An Android phone with **USB debugging** turned on:
  1. Open Settings → About phone and tap **Build number** 7 times.
  2. Open Settings → System → Developer options and turn on **USB debugging**.
  3. Connect the phone and allow debugging on its screen.
- Turn on FinderDroid in **System Settings → General → Login Items & Extensions → File System Extensions**. The menu bar app shows a hint with a button that opens this page.

## Building

```bash
brew install xcodegen
cd macos
xcodegen generate
open FinderDroid.xcodeproj
```

The Xcode project is generated from [`macos/project.yml`](macos/project.yml) and isn't committed. On the first build, `scripts/embed-adb.sh` downloads Android platform-tools into `macos/vendor/` and copies `adb` into `FinderDroid.app/Contents/MacOS/`.

To build from the command line and install:

```bash
cd macos
xcodebuild -project FinderDroid.xcodeproj -scheme FinderDroid -configuration Release \
  -derivedDataPath build -allowProvisioningUpdates build
cp -R build/Build/Products/Release/FinderDroid.app /Applications/
```

Run FinderDroid from `/Applications`. "Open at Login" is only turned on automatically there.

### Signing

FSKit modules need the `com.apple.developer.fskit.fsmodule` entitlement. Only a **paid Apple Developer team** can get it. A Personal Team or an ad-hoc signature isn't enough: macOS refuses to load the module.

The project is set up for team `MCTK43UR73` (`DEVELOPMENT_TEAM` in `project.yml`). To build with a different team, change that value. Xcode creates the certificates and profiles when you pass `-allowProvisioningUpdates`.

### Uninstalling

```bash
/Applications/FinderDroid.app/Contents/MacOS/FinderDroid --uninstall   # removes the login item
rm -rf /Applications/FinderDroid.app
```

## Project layout

```
macos/
  App/            menu bar app, device window, media sync, backups, volume mounting, Sparkle
  FileSystem/     FSKit module (FinderDroidFS): volume, items, reads and writes over adb
  Shared/         adb client: host, exec and sync protocols over TCP 127.0.0.1:5037
  scripts/        embed adb, build the DMG, generate the appcast, render icons
docs/images/      README images
.github/workflows/
  ci.yml          build on every push and pull request
  release.yml     on a v* tag: DMG and appcast.xml attached to a GitHub Release
```

## Releases and auto-update

```bash
git tag v0.2.0 && git push origin v0.2.0
```

`release.yml` does the following:

1. Builds the app.
2. Packs it into `FinderDroid-<version>.dmg`.
3. Signs the update with the Sparkle EdDSA key.
4. Publishes a GitHub Release with `appcast.xml`.

The app checks for updates at `https://github.com/rtmo0/macos-finder-android/releases/latest/download/appcast.xml`.

Repository secrets (Settings → Secrets and variables → Actions):

| Secret | Required | Purpose |
|---|---|---|
| `SPARKLE_PRIVATE_KEY` | yes | EdDSA private key that signs updates |
| `MACOS_CERTIFICATE_P12` | yes, for FSKit | base64 of the "Developer ID Application" certificate (.p12) |
| `MACOS_CERTIFICATE_PASSWORD` | yes, for FSKit | password of the .p12 |
| `APPLE_TEAM_ID` | yes, for FSKit | team ID of the certificate |
| `APPLE_ID`, `APPLE_APP_PASSWORD` | recommended | Apple ID and app-specific password for notarization |

Without a Developer ID certificate the build is signed ad-hoc. The app still runs, but the phone won't mount in Finder.

The Sparkle public key is in `project.yml` (`SPARKLE_PUBLIC_KEY`). The private key is kept in the macOS keychain under the account `finderdroid`. Export it with `generate_keys --account finderdroid -x <file>`. **Never commit it.**

## Known limitations

- Sync protocol v1 limits sizes to 32 bits, so files larger than 4 GB show the wrong size. The fix is to move to `LIS2`/`STA2`.
- Without root, `Android/data` and `Android/obb` can't be read, so they aren't backed up. Modern Android no longer supports app data backups (`adb backup`).
- Contacts, messages and call history aren't backed up yet.
- The device page is a separate window, not a page inside Finder. Finder's iPhone page uses private Apple frameworks that third-party apps can't extend.

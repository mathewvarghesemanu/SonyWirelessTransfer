# Sony Wireless Transfer

<p align="center">
  <img src="docs/BasicMode.png" alt="Sony Wireless Transfer in Basic mode, downloading only the new photos" width="420">
</p>

Sony Wireless Transfer is a native macOS app for Sony cameras that still support **Send to Computer** over Wi-Fi.

Maintained by Mathew Varghese. Based on [Sony Wireless Transfer](https://github.com/RoyHansson/SonyWirelessTransfer) by Roy Hansson.

Tested with a Sony A6400 (ILCE-6400). Other Sony cameras that pair over USB in MTP mode and support Send to Computer should work but have not been verified.

## What It Does

- Transfers photos and movies from a Sony camera over Wi-Fi
- Remembers your camera after the first successful transfer
- Can automatically start a transfer when the known camera appears on your network
- Preserves the camera-reported capture timestamp on downloaded files when available
- One-time USB pairing: set the camera's USB Connection to MTP and plug it in. The app pairs through Sony's PTP vendor commands 0x9280/0x9281 via ImageCaptureCore, which works on current macOS without admin rights. `tools/sony-ptp-register.swift` is a standalone diagnostic for it.
- Basic mode (default): one screen that pairs on its own when the camera is plugged in over USB (MTP), waits for Send to Computer, shows a progress ring with time left and a preview of the latest photo, and posts a notification when done
- Automatically resumes after the camera drops off Wi-Fi; files already on the Mac are skipped
- Advanced mode (switch at the top of the window or in Settings) keeps the manual IP, receiver controls, logs and unpairing
- Start, Pause, Resume and Stop controls (window and menu bar). Pause and Stop take effect after the current file so the camera session stays healthy; Stop also turns off automatic transfers until Start is pressed
- Click "Saving to …" at the bottom of the Basic screen to pick the save folder
- Downloads the newest photos first by default (Settings → "Newest photos first"; turn off to download from the start)
- Optional "Organize by date" setting saves into `Images/yyyy-MM-dd` folders
- Builds as a macOS app bundle and disk image (signed and notarized when a Developer ID is available)

## Project Status

This repository contains:

- the main macOS app
- a build script for the macOS `.app` and `.dmg`
- `tools/sony-ptp-register.swift`, a command-line pairing diagnostic

The main app code uses Apple system frameworks only.

## Build macOS From Source

Run the app directly:

```bash
HOME=$PWD/.build/swiftpm-home \
CLANG_MODULE_CACHE_PATH=$PWD/.build/ModuleCache \
SWIFTPM_MODULECACHE_OVERRIDE=$PWD/.build/ModuleCache \
swift run --disable-sandbox SonyWirelessMacOS
```

Create a packaged app and disk image:

```bash
chmod +x scripts/build_app.sh
zsh scripts/build_app.sh
```

That produces:

```text
dist/Sony Wireless Transfer.app
dist/Sony Wireless Transfer.dmg
```

## Build Notes

- No third-party packages or libraries are needed.

## License

Released under the [MIT License](LICENSE).

Copyright (c) 2026 Roy Hansson (original project) and Mathew Varghese (modifications). See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for what changed and for the removed Mass Storage helper.

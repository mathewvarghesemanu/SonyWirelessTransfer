# Sony Wireless Transfer

<p align="center">
  <img src="docs/SonyWirelessTransfer.png" alt="Sony Wireless Transfer screenshot" width="760">
</p>

Sony Wireless Transfer is a native macOS app for Sony cameras that still support **Send to Computer** over Wi-Fi.

It has been tested with a Sony A6000 and should also work with other compatible Sony models, but those have not been verified yet.

## What It Does

- Transfers photos and movies from a Sony camera over Wi-Fi
- Remembers your camera after the first successful transfer
- Can automatically start a transfer when the known camera appears on your network
- Preserves the camera-reported capture timestamp on downloaded files when available
- Includes an optional USB pairing step for cameras that need the one-time Sony wireless registration
  - Newer cameras (tested: ILCE-6400 / A6400): set the camera's USB Connection to MTP. The app pairs through Sony's PTP vendor commands 0x9280/0x9281 via ImageCaptureCore, which works on current macOS without admin rights.
  - Older cameras (A6000 era): if no MTP camera is found, the app falls back to the Mass Storage helper (`sony-guid-setter`).
  - `tools/sony-ptp-register.swift` is a standalone diagnostic for the MTP pairing.
- Basic mode (default): one screen that pairs on its own when the camera is plugged in over USB (MTP), waits for Send to Computer, shows a progress ring with time left and a preview of the latest photo, and posts a notification when done
- Automatically resumes after the camera drops off Wi-Fi; files already on the Mac are skipped
- Advanced mode (switch at the top of the window or in Settings) keeps the manual IP, receiver controls, logs and unpairing
- Optional "Organize by date" setting saves into `Images/yyyy-MM-dd` folders
- Ships as a signed and notarized macOS app bundle and disk image

## Project Status

This repository contains:

- the main macOS app
- the optional USB pairing helper source
- a build script for the macOS `.app` and `.dmg`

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

- The Wi-Fi transfer app itself does not need third-party Swift packages.
- The optional USB pairing helper uses `libusb`.
- If `libusb` is available locally, `scripts/build_app.sh` builds the helper from source and bundles the required notices.
- If `libusb` is not available, the app can still be built, but the USB pairing feature will be unavailable in the packaged app.

## License

The original project code is released under the [MIT License](LICENSE).

There is one important exception:

- the optional USB pairing helper in `sony-guid-setter.c` is derived from earlier third-party work and is documented separately
- `libusb` is also bundled only for that helper path

See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for the exact split.

## Third-Party Notice

This project intentionally keeps third-party code to a minimum.

At the time of writing, the only third-party-derived component is the optional USB pairing helper. The core Wi-Fi transfer app is separate from that helper.

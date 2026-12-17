# Third-Party Notices

## Origin

This app is a modified version of **Sony Wireless Transfer** by Roy Hansson:
https://github.com/RoyHansson/SonyWirelessTransfer

Copyright (c) 2026 Roy Hansson, released under the MIT License. The original
copyright and permission notice are kept in [LICENSE](LICENSE), as the MIT
License requires.

Changes by Mathew Varghese include USB pairing over MTP
(`SonyPTPRegistration.swift`), Basic mode (`BasicView.swift`), automatic resume
after Wi-Fi drops, transfer time estimates, notifications and date folders.

## Frameworks

The app is built with Apple system frameworks only (SwiftUI, AppKit,
Foundation, Darwin, ServiceManagement, ImageCaptureCore, QuickLookThumbnailing,
UserNotifications). It uses no third-party packages.

## Removed Component

Earlier versions bundled an optional Mass Storage pairing helper
(`sony-guid-setter.c`, LGPL-2.1-or-later, derived from `xusb.c` by Pete Batard
and Sony GUID research by Clemens Fruhwirth) linked against `libusb`. It has
been removed; pairing now uses MTP through ImageCaptureCore. This app contains
no LGPL code.

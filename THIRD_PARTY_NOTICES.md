# Third-Party Notices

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

import QuickLookThumbnailing
import SwiftUI

/// The simple screen: one status, one action. Pairing and transfers run on their own.
struct BasicView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 12)

            statusContent
                .frame(maxWidth: .infinity)
                .padding(28)
                .background(
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .fill(BasicPalette.card)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .stroke(Color.black.opacity(0.05), lineWidth: 1)
                )
                .shadow(color: Color.black.opacity(0.06), radius: 18, y: 8)
                .animation(.easeInOut(duration: 0.25), value: model.basicStatus)

            if let error = model.friendlyErrorText, model.basicStatus != .transferring {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(BasicPalette.warning)
                    .padding(.top, 14)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 12)

            footer
        }
    }

    @ViewBuilder
    private var statusContent: some View {
        switch model.basicStatus {
        case .needsPairing:
            stateLayout(
                symbol: "cable.connector",
                tint: BasicPalette.accent,
                title: "Pair your camera",
                message: "One-time setup. The app pairs on its own as soon as the camera is plugged in."
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    stepRow(1, "On the camera: Menu → Network → USB Connection → MTP")
                    stepRow(2, "Plug the camera into this Mac with a USB cable")
                }
                .padding(.top, 4)

                if model.friendlyErrorText != nil {
                    Button("Try Again") { model.startAutoPairing() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Waiting for the camera…")
                            .font(.callout)
                            .foregroundStyle(BasicPalette.subtleInk)
                    }
                }
            }

        case .pairing:
            stateLayout(
                symbol: "link",
                tint: BasicPalette.accent,
                title: "Pairing…",
                message: "Keep the camera plugged in. This takes a few seconds."
            ) {
                ProgressView().controlSize(.large)
            }

        case .waitingForCamera:
            stateLayout(
                symbol: "wifi",
                tint: BasicPalette.success,
                title: "Ready",
                message: "Unplug the USB cable if it's still connected. Then, on the camera:"
            ) {
                menuPath
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Photos start downloading as soon as the camera connects.")
                        .font(.callout)
                        .foregroundStyle(BasicPalette.subtleInk)
                }
                if model.canStartTransferNow {
                    Button {
                        model.startTransferNow()
                    } label: {
                        Label("Start Now", systemImage: "play.fill")
                    }
                    .buttonStyle(.bordered)
                    .help("Use this if the camera is already on Send to Computer.")
                }
            }

        case .connecting:
            stateLayout(
                symbol: "antenna.radiowaves.left.and.right",
                tint: BasicPalette.accent,
                title: "Connecting…",
                message: "Found the camera. Opening the connection."
            ) {
                ProgressView().controlSize(.large)
                transferControls
            }

        case .transferring, .paused:
            transferringContent

        case .resuming:
            stateLayout(
                symbol: "arrow.clockwise.circle",
                tint: BasicPalette.warning,
                title: "Connection lost",
                message: "\(model.sessionSavedCount) saved so far. Restart Send to Computer on the camera to continue. Photos already on this Mac are skipped."
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    stepRow(1, "On the camera, exit Send to Computer (back or cancel button)")
                    stepRow(2, "Choose Menu → Network → Send to Computer again")
                }
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Continues automatically once the camera reconnects.")
                        .font(.callout)
                        .foregroundStyle(BasicPalette.subtleInk)
                }
                Button {
                    model.stopTransfer()
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .buttonStyle(.bordered)
            }

        case .stopped:
            stateLayout(
                symbol: "stop.circle",
                tint: BasicPalette.subtleInk,
                title: "Transfer stopped",
                message: "\(model.sessionSavedCount) saved. The app won't start transfers on its own until you press Start."
            ) {
                HStack(spacing: 12) {
                    Button {
                        model.startTransferNow()
                    } label: {
                        Label("Start", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    Button("Open Folder") { model.openDestinationFolder() }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                }
                Text("If it doesn't connect, exit and reopen Send to Computer on the camera.")
                    .font(.caption)
                    .foregroundStyle(BasicPalette.subtleInk)
                    .multilineTextAlignment(.center)
            }

        case .finished:
            stateLayout(
                symbol: "checkmark.circle.fill",
                tint: BasicPalette.success,
                title: model.lastFinishedSummary ?? "Done",
                message: "Saved to \(model.destinationFolderName)."
            ) {
                if let url = model.lastSavedFileURL {
                    FileThumbnail(url: url, size: 120)
                }
                HStack(spacing: 12) {
                    Button("Open Folder") { model.openDestinationFolder() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    Button("Done") { model.dismissFinishedSummary() }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                }
                if model.canStartTransferNow {
                    Button("Check for New Photos") { model.startTransferNow() }
                        .buttonStyle(.link)
                        .help("Connects again if the camera is still on Send to Computer.")
                }
            }
        }
    }

    private var transferringContent: some View {
        let snapshot = model.transferProgress
        let total = snapshot.totalFiles
        let completed = snapshot.completedFiles
        let fraction = total == 0 ? 0 : Double(completed) / Double(total)
        let isPaused = model.basicStatus == .paused
        let isMidFile = snapshot.currentFileTotalBytes > 0 && snapshot.currentFileBytes < snapshot.currentFileTotalBytes

        return VStack(spacing: 18) {
            ZStack {
                Circle()
                    .stroke(BasicPalette.track, lineWidth: 12)
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(isPaused ? BasicPalette.warning : BasicPalette.accent, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeInOut(duration: 0.3), value: fraction)

                if let url = model.lastSavedFileURL {
                    FileThumbnail(url: url, size: 96)
                        .clipShape(Circle())
                } else {
                    Text("\(Int(fraction * 100))%")
                        .font(.system(size: 28, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(BasicPalette.ink)
                }
            }
            .frame(width: 150, height: 150)

            VStack(spacing: 6) {
                Text(headline(for: snapshot))
                    .font(.system(size: 24, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(BasicPalette.ink)

                if snapshot.skippedExisting > 0 {
                    Text("\(snapshot.skippedExisting) already on this Mac, skipped")
                        .font(.caption)
                        .foregroundStyle(BasicPalette.subtleInk)
                }

                if model.isStopRequested {
                    Text("Stopping after this file…")
                        .font(.callout)
                        .foregroundStyle(BasicPalette.warning)
                } else if isPaused {
                    Text(isMidFile ? "Pausing after this file…" : "Paused")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(BasicPalette.warning)
                } else {
                    Text([model.timeRemainingText, model.transferRateText].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(BasicPalette.subtleInk)
                }

                if !snapshot.currentFileName.isEmpty {
                    Text(snapshot.currentFileName)
                        .font(.system(.footnote, design: .monospaced))
                        .foregroundStyle(BasicPalette.subtleInk)
                }
            }

            transferControls

            Text("Keep the camera on and near your Wi-Fi router.")
                .font(.caption)
                .foregroundStyle(BasicPalette.subtleInk)
        }
    }

    /// While listing, totalFiles is every file on the camera, so only count once
    /// the already-on-Mac check has run.
    private func headline(for snapshot: TransferProgressSnapshot) -> String {
        if snapshot.phase == .listing { return "Checking the camera…" }
        if snapshot.totalFiles == 0 {
            return snapshot.skippedExisting > 0 ? "No new photos" : "Checking the camera…"
        }
        return "\(snapshot.completedFiles) of \(snapshot.totalFiles) new"
    }

    private var transferControls: some View {
        HStack(spacing: 12) {
            if model.basicStatus == .paused {
                Button {
                    model.resumeTransfer()
                } label: {
                    Label("Resume", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button {
                    model.pauseTransfer()
                } label: {
                    Label("Pause", systemImage: "pause.fill")
                }
                .buttonStyle(.bordered)
                .disabled(model.basicStatus != .transferring)
            }

            Button {
                model.stopTransfer()
            } label: {
                Label("Stop", systemImage: "stop.fill")
            }
            .buttonStyle(.bordered)
            .disabled(model.isStopRequested)
        }
        .controlSize(.large)
    }

    private var menuPath: some View {
        HStack(spacing: 6) {
            pathChip("Menu", symbol: "line.3.horizontal")
            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(BasicPalette.subtleInk)
            pathChip("Network", symbol: "network")
            Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(BasicPalette.subtleInk)
            pathChip("Send to Computer", symbol: "laptopcomputer")
        }
    }

    private func pathChip(_ title: String, symbol: String) -> some View {
        Label(title, systemImage: symbol)
            .font(.callout.weight(.medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(BasicPalette.panel, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.black.opacity(0.06), lineWidth: 1)
            )
            .foregroundStyle(BasicPalette.ink)
    }

    private func stepRow(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)")
                .font(.callout.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(BasicPalette.accent, in: Circle())
            Text(text)
                .font(.callout)
                .foregroundStyle(BasicPalette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func stateLayout<Extra: View>(
        symbol: String,
        tint: Color,
        title: String,
        message: String,
        @ViewBuilder extra: () -> Extra
    ) -> some View {
        VStack(spacing: 16) {
            Image(systemName: symbol)
                .font(.system(size: 44, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 88, height: 88)
                .background(tint.opacity(0.12), in: Circle())

            Text(title)
                .font(.system(size: 26, weight: .semibold, design: .rounded))
                .foregroundStyle(BasicPalette.ink)
                .multilineTextAlignment(.center)

            Text(message)
                .font(.callout)
                .foregroundStyle(BasicPalette.subtleInk)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            extra()
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button {
                model.chooseDestinationFolder()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "folder")
                    Text("Saving to \(model.destinationFolderName)")
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                }
                .font(.callout)
                .foregroundStyle(BasicPalette.subtleInk)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Choose where photos are saved: \(model.destinationPath)")
            Spacer()
            Button("Open Folder") { model.openDestinationFolder() }
                .buttonStyle(.bordered)
        }
        .padding(.horizontal, 6)
    }
}

/// Finder-style preview of a saved photo (RAW files included).
struct FileThumbnail: View {
    let url: URL
    let size: CGFloat
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "photo")
                    .font(.system(size: size * 0.35))
                    .foregroundStyle(BasicPalette.subtleInk)
            }
        }
        .frame(width: size, height: size)
        .background(BasicPalette.panel)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .task(id: url) {
            let request = QLThumbnailGenerator.Request(
                fileAt: url,
                size: CGSize(width: size, height: size),
                scale: NSScreen.main?.backingScaleFactor ?? 2,
                representationTypes: .thumbnail
            )
            if let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
                image = representation.nsImage
            }
        }
    }
}

enum BasicPalette {
    static let ink = Color(red: 0.13, green: 0.14, blue: 0.17)
    static let subtleInk = Color(red: 0.38, green: 0.40, blue: 0.45)
    static let card = Color(red: 0.985, green: 0.987, blue: 0.992)
    static let panel = Color(red: 0.970, green: 0.974, blue: 0.980)
    static let track = Color.black.opacity(0.07)
    static let accent = Color(red: 0.20, green: 0.45, blue: 0.82)
    static let success = Color(red: 0.20, green: 0.60, blue: 0.35)
    static let warning = Color(red: 0.80, green: 0.45, blue: 0.15)
}

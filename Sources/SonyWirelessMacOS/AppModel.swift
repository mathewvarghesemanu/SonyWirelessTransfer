import AppKit
import Foundation
import UserNotifications

struct LogLine: Identifiable {
    let id = UUID()
    let timestamp = Date()
    let message: String
}

struct KnownCameraRecord: Codable {
    let ipAddress: String
    let macAddress: String?
    let usn: String?
    let modelHint: String?
    let cameraName: String?
    let cameraGUID: String?
    let lastSeenAt: Date
}

/// What the simple (Basic mode) screen shows.
enum BasicStatus: Equatable {
    case needsPairing
    case pairing
    case waitingForCamera
    case connecting
    case transferring
    case paused
    case resuming
    case stopped
    case finished
}

@MainActor
final class AppModel: ObservableObject {
    /// Basic mode hides the technical controls and runs pairing and transfers on its own.
    @Published var isAdvancedMode: Bool {
        didSet {
            UserDefaults.standard.set(isAdvancedMode, forKey: Keys.isAdvancedMode)
            appendLog(isAdvancedMode ? "Switched to Advanced mode." : "Switched to Basic mode.")
            applyBasicModeAutomation()
        }
    }

    /// Downloads the most recent shots first so they can be edited while older ones load.
    @Published var newestFirst: Bool {
        didSet { UserDefaults.standard.set(newestFirst, forKey: Keys.newestFirst) }
    }

    /// Saves files into yyyy-MM-dd subfolders by capture date.
    @Published var organizeByDate: Bool {
        didSet { UserDefaults.standard.set(organizeByDate, forKey: Keys.organizeByDate) }
    }

    @Published private(set) var isPairing = false
    @Published private(set) var friendlyErrorText: String?
    @Published private(set) var isWaitingToResume = false
    @Published private(set) var lastFinishedSummary: String?
    @Published private(set) var lastSavedFileURL: URL?
    @Published private(set) var sessionSavedCount = 0
    @Published private(set) var transferRateText = ""
    @Published private(set) var timeRemainingText = ""
    /// Pause takes effect after the current file; the transfer then waits with the session open.
    @Published private(set) var isPauseRequested = false
    @Published private(set) var isStopRequested = false
    /// Set by Stop: blocks automatic transfers until the user presses Start.
    @Published private(set) var isStoppedByUser = false
    @Published var destinationPath: String {
        didSet { UserDefaults.standard.set(destinationPath, forKey: Keys.destinationPath) }
    }

    @Published var manualIPAddress: String {
        didSet { UserDefaults.standard.set(manualIPAddress, forKey: Keys.manualIPAddress) }
    }

    @Published var autoTransferEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoTransferEnabled, forKey: Keys.autoTransferEnabled)
            updateAutomaticTransferMonitoring()
        }
    }

    @Published var launchAtLoginEnabled = false
    @Published private(set) var transferProgress = TransferProgressSnapshot.idle
    @Published private(set) var currentTransferSummary = ""
    @Published private(set) var knownCameraDescription = "No remembered camera yet. Run one manual transfer to save it."
    @Published private(set) var registrationStatusText = "Pair once over USB if needed."
    @Published private(set) var isRegistrationComplete: Bool {
        didSet {
            UserDefaults.standard.set(isRegistrationComplete, forKey: Keys.isRegistrationComplete)
            refreshStatusTexts()
            updateAutomaticTransferMonitoring()
        }
    }

    @Published private(set) var isListening = false
    @Published private(set) var isManualReceiverActive = false
    @Published private(set) var isTransferring = false
    @Published private(set) var lastDetectedIP = ""
    @Published private(set) var logs: [LogLine] = []
    @Published private(set) var receiverDetailText = AppModel.receiverIdleText
    @Published private(set) var isCameraFound = false

    var hasKnownCamera: Bool { knownCamera != nil }
    var isAutomaticTransferAvailable: Bool { isRegistrationComplete && knownCamera != nil }
    var isAutomaticTransferMonitoring: Bool { autoTransferEnabled && isAutomaticTransferAvailable }
    var shouldShowUSBRegistrationAction: Bool { !isRegistrationComplete }
    var canUnpairCamera: Bool { isRegistrationComplete || knownCamera != nil }
    var shouldShowPairingSection: Bool { knownCamera == nil }
    var receiverStatusLabel: String {
        if isCameraFound { return "Camera Found" }
        if isAutomaticTransferMonitoring { return "Automatic" }
        if isManualReceiverActive { return "Searching" }
        return "Receiver Off"
    }
    var receiverSummaryText: String {
        if isCameraFound { return receiverDetailText }
        if isAutomaticTransferMonitoring { return "Automatic search is running in the background." }
        if isManualReceiverActive { return "Searching for the camera on Wi-Fi." }
        return "Receiver is idle."
    }
    var receiverControlButtonTitle: String {
        if isAutomaticTransferMonitoring {
            return "Automatic Search Active"
        }
        return isManualReceiverActive ? "Stop Receiver" : "Start Receiver"
    }
    var isReceiverControlEnabled: Bool {
        !isAutomaticTransferMonitoring
    }
    var receiverControlHintText: String {
        if isAutomaticTransferMonitoring { return "Searching in the background every 10 seconds." }
        if isCameraFound { return "Camera found and ready." }
        if isManualReceiverActive { return "Checking detected addresses." }
        return "Idle."
    }
    var automaticTransferDescription: String {
        isAutomaticTransferAvailable
            ? "Keeps checking for your saved camera every 10 seconds and starts transferring in the background."
            : "Available after the first successful transfer."
    }
    var menuBarSystemImage: String {
        if isTransferring { return "square.and.arrow.down.fill" }
        if isWaitingToResume { return "arrow.clockwise" }
        return "camera"
    }
    var basicStatus: BasicStatus {
        if isPairing { return .pairing }
        if !isRegistrationComplete { return .needsPairing }
        if isTransferring {
            if isPauseRequested && !isStopRequested { return .paused }
            switch transferProgress.phase {
            case .listing, .transferring: return .transferring
            default: return .connecting
            }
        }
        if isWaitingToResume { return .resuming }
        if isStoppedByUser { return .stopped }
        if lastFinishedSummary != nil { return .finished }
        return .waitingForCamera
    }

    var destinationFolderName: String {
        URL(fileURLWithPath: destinationPath).lastPathComponent
    }

    var menuBarStatusText: String {
        if !isAdvancedMode {
            switch basicStatus {
            case .needsPairing: return "Not paired. Plug the camera in over USB (MTP)."
            case .pairing: return "Pairing with the camera…"
            case .waitingForCamera: return "Ready. Choose Send to Computer on the camera."
            case .connecting: return "Connecting to the camera…"
            case .transferring: return currentTransferSummary.isEmpty ? "Transferring…" : currentTransferSummary
            case .paused: return "Paused. \(sessionSavedCount) saved so far."
            case .resuming: return "Connection lost. On the camera, exit Send to Computer and choose it again."
            case .stopped: return "Stopped. \(sessionSavedCount) saved."
            case .finished: return lastFinishedSummary ?? "Done."
            }
        }
        if isTransferring {
            return currentTransferSummary.isEmpty ? "Transferring…" : currentTransferSummary
        }
        if isAutomaticTransferMonitoring {
            return hasKnownCamera ? "Watching for \(knownCameraTitle)" : "Automatic transfer is waiting for a known camera."
        }
        if isManualReceiverActive {
            return "Manual receiver is running."
        }
        return "Idle"
    }

    var knownCameraTitle: String {
        Self.cameraDisplayName(for: knownCamera) ?? "Sony camera"
    }

    var knownCameraDetailsText: String {
        guard let knownCamera else { return "" }
        return [knownCamera.ipAddress, knownCamera.macAddress].compactMap { $0 }.joined(separator: " • ")
    }

    var knownCameraCaptionText: String {
        "Known Camera"
    }

    private let listener = SSDPListener()
    private let transferRunner = SonyTransfer()
    private var ptpRegistrar: SonyPTPRegistrar?
    private var autoPairRegistrar: SonyPTPRegistrar?
    private var resumeAttempts = 0
    private var runStartedAt: Date?
    private var runSavedBytes: UInt64 = 0
    private var runSavedFiles = 0
    private var didRequestNotificationPermission = false
    private var isSessionResetPending = false
    private var transferControl: TransferControl?
    /// Set when a transfer completes. The camera keeps advertising while it stays on
    /// Send to Computer, so without this the app would reconnect and re-list every few
    /// seconds. Cleared once the camera goes quiet (a new session) or Start is pressed.
    private var isWaitingForNewCameraSession = false
    private var recentEventDates: [String: Date] = [:]
    private var automaticTransferTimer: DispatchSourceTimer?
    private var pendingAutomaticTransferWorkItem: DispatchWorkItem?
    private var lastKnownCameraAdvertisementAt: Date?
    private var automaticTransferLastAttemptAt: Date?
    private var isProbingKnownCamera = false
    private var isConfirmingDetectedCamera = false
    private var probedAddresses: Set<String> = []
    private var didRememberKnownCameraDuringCurrentTransfer = false
    private var knownCamera: KnownCameraRecord? {
        didSet {
            persistKnownCamera()
            refreshStatusTexts()
            updateAutomaticTransferMonitoring()
        }
    }

    init() {
        let defaults = UserDefaults.standard
        destinationPath = defaults.string(forKey: Keys.destinationPath) ?? Self.defaultDestinationPath()
        manualIPAddress = defaults.string(forKey: Keys.manualIPAddress) ?? ""
        autoTransferEnabled = defaults.object(forKey: Keys.autoTransferEnabled) as? Bool ?? false
        isRegistrationComplete = defaults.object(forKey: Keys.isRegistrationComplete) as? Bool ?? false
        isAdvancedMode = defaults.object(forKey: Keys.isAdvancedMode) as? Bool ?? false
        organizeByDate = defaults.object(forKey: Keys.organizeByDate) as? Bool ?? false
        newestFirst = defaults.object(forKey: Keys.newestFirst) as? Bool ?? true
        launchAtLoginEnabled = LaunchAtLoginManager.isEnabled()
        knownCamera = Self.loadKnownCamera()
        refreshStatusTexts()

        if !isAutomaticTransferAvailable {
            autoTransferEnabled = false
            defaults.set(false, forKey: Keys.autoTransferEnabled)
        }

        listener.onEvent = { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleDiscovery(event)
            }
        }

        appendLog("Choose a folder, then use Connect to Computer on the camera. Automatic transfer can keep watching in the background once a known camera is saved.")
        updateAutomaticTransferMonitoring()
        applyBasicModeAutomation()
    }

    // MARK: - Basic mode

    /// In Basic mode the app pairs, listens and transfers without any buttons.
    private func applyBasicModeAutomation() {
        guard !isAdvancedMode else {
            stopAutoPairing()
            return
        }

        guard isRegistrationComplete else {
            startAutoPairing()
            return
        }
        stopAutoPairing()

        if isAutomaticTransferAvailable {
            if !autoTransferEnabled {
                autoTransferEnabled = true
            }
        } else if !isTransferring {
            startListening()
        }
    }

    /// Waits for the camera to be plugged in over USB (MTP), then pairs it.
    func startAutoPairing() {
        guard autoPairRegistrar == nil, ptpRegistrar == nil, !isRegistrationComplete else { return }
        friendlyErrorText = nil
        let registrar = SonyPTPRegistrar(
            guid: SonyTransfer.sonyInitiatorGUID,
            hostName: SonyTransfer.sonyInitiatorName,
            searchTimeout: .infinity
        )
        registrar.onCameraFound = { [weak self] in
            self?.isPairing = true
            self?.appendLog("Camera plugged in over USB. Pairing…")
        }
        autoPairRegistrar = registrar
        appendLog("Waiting for the camera over USB (USB Connection: MTP) to pair.")
        registrar.register { [weak self] result in
            guard let self else { return }
            self.autoPairRegistrar = nil
            self.isPairing = false
            switch result {
            case .success(let output):
                self.appendLog(output)
                self.friendlyErrorText = nil
                self.markRegistrationComplete(reason: "Paired over USB. Unplug the camera and choose Send to Computer.")
                self.notify(title: "Camera paired", body: "Unplug the camera, then choose Send to Computer on it.")
            case .failure(SonyPTPRegistrar.Failure.cancelled):
                return
            case .failure(SonyPTPRegistrar.Failure.cameraRemoved):
                self.appendLog("Camera unplugged before pairing finished.")
                self.friendlyErrorText = "The camera was unplugged before pairing finished. Plug it in again."
                self.applyBasicModeAutomation()
            case .failure(SonyPTPRegistrar.Failure.openSession):
                self.appendLog("Pairing failed: another app is using the camera.")
                self.friendlyErrorText = "Another app (Photos or Image Capture) is using the camera. Quit it, then click Try Again."
            case .failure(SonyPTPRegistrar.Failure.unsupported):
                self.appendLog("Pairing failed: camera does not support MTP pairing.")
                self.friendlyErrorText = "This camera doesn't support pairing over USB (MTP), so it can't be used with this app."
            case .failure(let error):
                self.appendLog("Pairing failed: \(error.localizedDescription)")
                self.friendlyErrorText = "Pairing didn't work. Unplug the camera, plug it back in, then click Try Again."
            }
        }
    }

    private func stopAutoPairing() {
        guard let registrar = autoPairRegistrar else { return }
        autoPairRegistrar = nil
        isPairing = false
        registrar.cancel()
    }

    // MARK: - Transfer controls

    var canStartTransferNow: Bool {
        !isTransferring && startTransferAddress != nil
    }

    private var startTransferAddress: String? {
        let manual = manualIPAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        return knownCamera?.ipAddress ?? (lastDetectedIP.isEmpty ? nil : lastDetectedIP) ?? (manual.isEmpty ? nil : manual)
    }

    /// Start button: clears a previous Stop and connects to the camera right away.
    func startTransferNow() {
        isStoppedByUser = false
        isWaitingForNewCameraSession = false
        guard let address = startTransferAddress else {
            appendLog("No camera address yet. Choose Send to Computer on the camera.")
            return
        }
        startTransfer(from: address, reason: "Start pressed", userInitiated: true)
    }

    func pauseTransfer() {
        guard isTransferring, let transferControl, !isPauseRequested else { return }
        transferControl.setPaused(true)
        isPauseRequested = true
        appendLog("Pausing after the current file.")
    }

    func resumeTransfer() {
        guard let transferControl, isPauseRequested else { return }
        transferControl.setPaused(false)
        isPauseRequested = false
        runStartedAt = Date()
        runSavedBytes = 0
        runSavedFiles = 0
        appendLog("Transfer resumed.")
    }

    func stopTransfer() {
        isStoppedByUser = true
        cancelAutomaticTransferScheduling()
        if isWaitingToResume {
            isWaitingToResume = false
            appendLog("Stopped. Automatic transfers are off until you press Start.")
            return
        }
        guard isTransferring, let transferControl else { return }
        transferControl.requestStop()
        isStopRequested = true
        appendLog("Stopping after the current file.")
    }

    func dismissFinishedSummary() {
        lastFinishedSummary = nil
    }

    private var shouldAutoResume: Bool {
        !isAdvancedMode || autoTransferEnabled
    }

    /// After a drop, check whether the camera is still on Wi-Fi and pick up where it left off.
    private func scheduleResumeAfterDrop(from ipAddress: String) {
        guard resumeAttempts < Self.maxResumeAttempts else {
            appendLog("Camera is not answering. Exit Send to Computer on the camera and choose it again.")
            notify(
                title: "Transfer paused",
                body: "On the camera, exit Send to Computer and choose it again. \(sessionSavedCount) saved so far."
            )
            return
        }
        resumeAttempts += 1
        let runner = transferRunner
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.resumeDelay * 1_000_000_000))
            guard let self, self.isWaitingToResume, !self.isTransferring else { return }
            let reachable = await Task.detached { runner.probeCameraAvailability(at: ipAddress) }.value
            guard self.isWaitingToResume, !self.isTransferring else { return }
            if reachable {
                self.startTransfer(from: ipAddress, reason: "resuming after the connection dropped", isResume: true)
            } else {
                self.appendLog("Camera left Wi-Fi. Waiting for Send to Computer again.")
            }
        }
    }

    private func notify(title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        let post = {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
        if didRequestNotificationPermission {
            post()
            return
        }
        didRequestNotificationPermission = true
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            if granted { post() }
        }
    }

    private func updateRateEstimate(with snapshot: TransferProgressSnapshot) {
        guard let runStartedAt, snapshot.phase == .transferring else {
            transferRateText = ""
            timeRemainingText = ""
            return
        }
        let partial = snapshot.currentFileBytes < snapshot.currentFileTotalBytes ? snapshot.currentFileBytes : 0
        let bytes = Double(runSavedBytes + partial)
        let elapsed = Date().timeIntervalSince(runStartedAt)
        guard elapsed > 2, bytes > 0 else {
            transferRateText = ""
            timeRemainingText = "Estimating time left…"
            return
        }
        let rate = bytes / elapsed
        transferRateText = "\(Self.byteFormatter.string(fromByteCount: Int64(rate)))/s"

        let remainingFiles = max(0, snapshot.totalFiles - snapshot.completedFiles)
        guard runSavedFiles > 0, remainingFiles > 0 else {
            timeRemainingText = remainingFiles == 0 ? "" : "Estimating time left…"
            return
        }
        let averageFileBytes = Double(runSavedBytes) / Double(runSavedFiles)
        let secondsLeft = (Double(remainingFiles) * averageFileBytes - Double(partial)) / rate
        timeRemainingText = Self.describeTimeLeft(max(0, secondsLeft))
    }

    private static func describeTimeLeft(_ seconds: Double) -> String {
        if seconds < 60 { return "Less than a minute left" }
        let minutes = Int((seconds / 60).rounded())
        if minutes < 60 { return "About \(minutes) min left" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "About \(hours) h left" : "About \(hours) h \(rest) min left"
    }

    static func friendlyMessage(for error: Error) -> String {
        if let error = error as? SonyTransferError {
            switch error {
            case .destinationMissing:
                return "The save folder is missing. Switch to Advanced mode to choose another folder."
            case .invalidIPAddress:
                return "That camera address doesn't look right."
            case .connectionFailed:
                return "Can't reach the camera. On the camera, exit Send to Computer and choose it again."
            case .protocolError:
                return "The camera stopped responding. Exit Send to Computer on the camera and choose it again."
            case .fileWriteFailed:
                return "Couldn't save a photo. Check the save folder and free disk space."
            }
        }
        return "The connection to the camera was lost."
    }

    // Sony cameras usually keep a dropped session open and refuse new ones until
    // Send to Computer is restarted, so only retry briefly before asking the user.
    private static let maxResumeAttempts = 2
    private static let resumeDelay: TimeInterval = 4
    private static let byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter
    }()

    func refreshDependencyStatus() {
        appendLog("Sony PTP/IP receiver is built in and ready.")
    }

    func toggleListening() {
        guard !isAutomaticTransferMonitoring else { return }
        isManualReceiverActive ? stopListening() : startListening()
    }

    func startListening() {
        guard !isManualReceiverActive else { return }

        isManualReceiverActive = true
        isCameraFound = false
        probedAddresses = []
        isConfirmingDetectedCamera = false
        applyReceiverWaitingState()
        refreshDiscoveryListener(startLog: "Receiver started. Waiting for the camera to appear on Wi-Fi.")
    }

    func stopListening() {
        guard isManualReceiverActive else { return }

        isManualReceiverActive = false
        isCameraFound = false
        applyReceiverWaitingState()
        refreshDiscoveryListener(
            stopLog: isAutomaticTransferMonitoring
                ? "Manual receiver stopped. Automatic transfer is still watching in the background."
                : "Receiver stopped."
        )
    }

    func chooseDestinationFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: destinationPath, isDirectory: true)

        if panel.runModal() == .OK, let selectedURL = panel.url {
            destinationPath = selectedURL.path
            appendLog("Destination folder set to \(selectedURL.path).")
        }
    }

    func openDestinationFolder() {
        NSWorkspace.shared.open(URL(fileURLWithPath: destinationPath, isDirectory: true))
    }

    func registerCameraViaUSB() {
        stopAutoPairing()
        guard ptpRegistrar == nil else { return }
        appendLog("Starting USB registration. Set the camera's USB Connection to MTP and plug it in.")
        let registrar = SonyPTPRegistrar(
            guid: SonyTransfer.sonyInitiatorGUID,
            hostName: SonyTransfer.sonyInitiatorName
        )
        ptpRegistrar = registrar
        registrar.register { [weak self] result in
            guard let self else { return }
            self.ptpRegistrar = nil
            switch result {
            case .success(let output):
                self.appendLog(output)
                self.markRegistrationComplete(reason: "USB registration finished. Unplug the camera and use Send to Computer.")
            case .failure(SonyPTPRegistrar.Failure.noCamera):
                self.appendLog("No camera found over USB. Set the camera's USB Connection to MTP, plug it in and try again.")
            case .failure(let error):
                self.appendLog("USB registration failed: \(error.localizedDescription)")
            }
        }
    }

    func removeKnownCamera() {
        autoTransferEnabled = false
        cancelAutomaticTransferScheduling()
        knownCamera = nil
        isRegistrationComplete = false
        isCameraFound = false
        receiverDetailText = Self.receiverIdleText
        lastDetectedIP = ""
        manualIPAddress = ""
        lastKnownCameraAdvertisementAt = nil
        automaticTransferLastAttemptAt = nil
        appendLog("Removed the known camera and reset the pairing state in the app.")
    }

    /// Clears the pairing saved in this app so the camera can be registered again.
    /// The camera keeps the old registration until a new USB registration overwrites it.
    func unpairCamera() {
        removeKnownCamera()
        appendLog("Unpaired. Set the camera's USB Connection to MTP, plug it in and click Register via USB to pair again.")
        lastFinishedSummary = nil
        isWaitingToResume = false
        friendlyErrorText = nil
        applyBasicModeAutomation()
    }

    func setLaunchAtLoginEnabled(_ enabled: Bool) {
        do {
            try LaunchAtLoginManager.setEnabled(enabled)
            launchAtLoginEnabled = LaunchAtLoginManager.isEnabled()
            appendLog(launchAtLoginEnabled ? "App will launch automatically at login." : "Launch at login disabled.")
        } catch {
            launchAtLoginEnabled = LaunchAtLoginManager.isEnabled()
            appendLog("Could not update launch at login: \(error.localizedDescription)")
        }
    }

    func useLastDetectedIP() {
        guard !lastDetectedIP.isEmpty else { return }
        manualIPAddress = lastDetectedIP
        appendLog("Manual IP updated to \(lastDetectedIP).")
    }

    func transferFromManualIPAddress() {
        let ipAddress = manualIPAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ipAddress.isEmpty else {
            appendLog("Enter a camera IP address first, or wait for the camera to appear on Wi-Fi.")
            return
        }

        isStoppedByUser = false
        startTransfer(from: ipAddress, reason: "manual request", userInitiated: true)
    }

    private func handleDiscovery(_ event: SSDPDiscoveryEvent) {
        guard isListening else { return }

        let isKnownMatch = matchesKnownCamera(event)
        if knownCamera != nil, !isKnownMatch {
            return
        }
        if knownCamera == nil, !event.isLikelySony {
            return
        }

        let dedupeKey = "\(event.sourceAddress)|\(event.firstLine)"
        let now = Date()

        if let lastSeen = recentEventDates[dedupeKey], now.timeIntervalSince(lastSeen) < 3 {
            return
        }

        recentEventDates[dedupeKey] = now
        recentEventDates = recentEventDates.filter { now.timeIntervalSince($0.value) < 30 }

        lastDetectedIP = event.sourceAddress
        if manualIPAddress.isEmpty {
            manualIPAddress = event.sourceAddress
        }

        if isKnownMatch {
            let previousAdvertisementAt = lastKnownCameraAdvertisementAt
            if let previousAdvertisementAt,
               now.timeIntervalSince(previousAdvertisementAt) > Self.automaticTransferAdvertisementWindow {
                isWaitingForNewCameraSession = false
            }
            rememberKnownCamera(from: event, fallbackIdentity: nil, lastSeenAt: now)
            lastKnownCameraAdvertisementAt = now
            if previousAdvertisementAt == nil || now.timeIntervalSince(previousAdvertisementAt!) > 10 {
                appendLog("Known camera seen at \(event.sourceAddress).")
            }
            if autoTransferEnabled && isAutomaticTransferAvailable {
                handleAutomaticKnownCameraDetection(from: event, lastSeenAt: now)
                return
            }
        } else {
            let label = event.isLikelySony ? "Sony-like device" : "Network device"
            appendLog("\(label) seen at \(event.sourceAddress).")
        }

        let basicFirstTransfer = !isAdvancedMode && isRegistrationComplete && !isTransferring
        confirmDetectedCamera(
            from: event,
            shouldAutoTransfer: basicFirstTransfer || (autoTransferEnabled && isAutomaticTransferAvailable && isKnownMatch)
        )
    }

    private func handleAutomaticKnownCameraDetection(from event: SSDPDiscoveryEvent, lastSeenAt: Date) {
        let ipAddress = event.sourceAddress
        isCameraFound = true
        lastDetectedIP = ipAddress
        manualIPAddress = ipAddress
        receiverDetailText = "\(cameraDisplayName(for: event)) at \(ipAddress)"
        refreshDiscoveryListener()
        scheduleAutomaticTransfer(
            from: ipAddress,
            reason: "automatic Wi-Fi detection",
            earliestStart: lastSeenAt.addingTimeInterval(Self.automaticTransferWarmupDelay)
        )
    }

    private func confirmDetectedCamera(from event: SSDPDiscoveryEvent, shouldAutoTransfer: Bool) {
        let ipAddress = event.sourceAddress
        guard probedAddresses.insert(ipAddress).inserted else { return }
        guard !isConfirmingDetectedCamera else { return }

        isConfirmingDetectedCamera = true
        receiverDetailText = "Checking \(ipAddress)…"
        let transferRunner = transferRunner

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let didConfirmCamera = transferRunner.probeCameraAvailability(at: ipAddress)

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isConfirmingDetectedCamera = false
                guard self.isListening, !self.isCameraFound else { return }

                guard didConfirmCamera else {
                    self.receiverDetailText = Self.receiverScanningText
                    return
                }

                self.lastDetectedIP = ipAddress
                self.manualIPAddress = ipAddress
                self.isCameraFound = true
                self.receiverDetailText = "\(self.cameraDisplayName(for: event)) at \(ipAddress)"
                self.appendLog("Camera found at \(ipAddress).")
                self.isManualReceiverActive = false
                self.refreshDiscoveryListener()

                if shouldAutoTransfer {
                    self.startTransfer(from: ipAddress, reason: "automatic Wi-Fi detection")
                }
            }
        }
    }

    private func startTransfer(from ipAddress: String, reason: String, isResume: Bool = false, userInitiated: Bool = false) {
        guard !isTransferring else {
            appendLog("Ignoring transfer request for \(ipAddress) because a transfer is already running.")
            return
        }
        guard userInitiated || !isStoppedByUser else { return }
        guard userInitiated || isResume || !isWaitingForNewCameraSession else { return }

        let control = TransferControl()
        transferControl = control
        isPauseRequested = false
        isStopRequested = false

        if !isResume {
            resumeAttempts = 0
        }
        // A new session only replaces the last result once it actually saves a file,
        // so a quick re-check that finds nothing new keeps "N files saved" on screen.
        if !isResume && !isWaitingToResume {
            isSessionResetPending = true
        }
        isWaitingToResume = false
        friendlyErrorText = nil
        runStartedAt = Date()
        runSavedBytes = 0
        runSavedFiles = 0
        transferRateText = ""
        timeRemainingText = ""

        cancelAutomaticTransferScheduling()
        didRememberKnownCameraDuringCurrentTransfer = false
        isTransferring = true
        transferProgress = TransferProgressSnapshot(
            phase: .connecting,
            totalFiles: 0,
            completedFiles: 0,
            currentFileName: "",
            currentFileBytes: 0,
            currentFileTotalBytes: 0,
            downloadedImages: 0,
            downloadedMovies: 0,
            skippedExisting: 0
        )
        currentTransferSummary = "Connecting to \(ipAddress)…"
        appendLog("Starting transfer from \(ipAddress) (\(reason)).")

        transferRunner.transfer(
            from: ipAddress,
            destinationPath: destinationPath,
            organizeByDate: organizeByDate,
            newestFirst: newestFirst,
            control: control,
            progress: { [weak self] message in
                Task { @MainActor [weak self] in
                    self?.appendLog(message)
                }
            },
            progressUpdate: { [weak self] snapshot in
                Task { @MainActor [weak self] in
                    self?.transferProgress = snapshot
                    self?.currentTransferSummary = Self.describeProgress(snapshot)
                    self?.updateRateEstimate(with: snapshot)
                }
            },
            firstDownloadedFile: { [weak self] identity in
                Task { @MainActor [weak self] in
                    self?.rememberKnownCameraAfterFirstDownload(from: ipAddress, identity: identity)
                }
            },
            fileSaved: { [weak self] url, bytes in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.isSessionResetPending {
                        self.isSessionResetPending = false
                        self.sessionSavedCount = 0
                        self.lastFinishedSummary = nil
                    }
                    self.runSavedBytes += bytes
                    self.runSavedFiles += 1
                    self.sessionSavedCount += 1
                    self.lastSavedFileURL = url
                }
            }
        ) { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isTransferring = false
                self.transferControl = nil
                self.isPauseRequested = false
                self.isStopRequested = false

                switch result {
                case .success(let outcome) where outcome.wasStopped:
                    self.isSessionResetPending = false
                    self.rememberSuccessfulTransfer(from: ipAddress, outcome: outcome, emitLog: false)
                    self.currentTransferSummary = "Stopped."
                    self.appendLog("Transfer stopped. \(self.sessionSavedCount) file(s) saved in this session.")
                case .success(let outcome):
                    self.isWaitingForNewCameraSession = true
                    self.rememberSuccessfulTransfer(
                        from: ipAddress,
                        outcome: outcome,
                        emitLog: !self.didRememberKnownCameraDuringCurrentTransfer
                    )
                    self.transferProgress = TransferProgressSnapshot(
                        phase: .finished,
                        totalFiles: outcome.downloadedImages + outcome.downloadedMovies + outcome.skippedExisting,
                        completedFiles: outcome.downloadedImages + outcome.downloadedMovies + outcome.skippedExisting,
                        currentFileName: "",
                        currentFileBytes: 0,
                        currentFileTotalBytes: 0,
                        downloadedImages: outcome.downloadedImages,
                        downloadedMovies: outcome.downloadedMovies,
                        skippedExisting: outcome.skippedExisting
                    )
                    self.currentTransferSummary = "Finished. \(outcome.downloadedImages) image(s), \(outcome.downloadedMovies) movie(s), \(outcome.skippedExisting) skipped."
                    self.resumeAttempts = 0
                    let newFiles = outcome.downloadedImages + outcome.downloadedMovies
                    if self.isSessionResetPending {
                        self.isSessionResetPending = false
                        if self.lastFinishedSummary == nil {
                            self.lastFinishedSummary = "Everything is already on this Mac"
                        }
                    } else if self.sessionSavedCount > 0 {
                        let noun = self.sessionSavedCount == 1 ? "file" : "files"
                        self.lastFinishedSummary = "\(self.sessionSavedCount) new \(noun) saved"
                        if newFiles > 0 {
                            self.notify(
                                title: "Transfer complete",
                                body: "\(self.sessionSavedCount) new \(noun) saved to \(self.destinationFolderName)."
                            )
                        }
                    } else {
                        self.lastFinishedSummary = "Everything is already on this Mac"
                    }
                    let trimmedOutput = outcome.output.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmedOutput.isEmpty {
                        self.appendLog("Transfer finished successfully.")
                    } else {
                        self.appendLog("Transfer finished successfully.\n\(trimmedOutput)")
                    }
                case .failure(let error):
                    self.currentTransferSummary = "Transfer failed."
                    self.appendLog("Transfer failed: \(error.localizedDescription)")
                    self.friendlyErrorText = Self.friendlyMessage(for: error)
                    if self.shouldAutoResume, !self.isStoppedByUser, !Self.isLocalError(error) {
                        self.isWaitingToResume = true
                        self.scheduleResumeAfterDrop(from: ipAddress)
                    }
                }
                self.transferRateText = ""
                self.timeRemainingText = ""
                self.runStartedAt = nil

                if !self.isAdvancedMode && !self.isAutomaticTransferAvailable {
                    self.isCameraFound = false
                    self.startListening()
                }

                if self.autoTransferEnabled {
                    self.isCameraFound = false
                    self.applyReceiverWaitingState()
                    self.refreshDiscoveryListener()
                }

                self.didRememberKnownCameraDuringCurrentTransfer = false
            }
        }
    }

    private static func isLocalError(_ error: Error) -> Bool {
        guard let error = error as? SonyTransferError else { return false }
        switch error {
        case .destinationMissing, .fileWriteFailed, .invalidIPAddress: return true
        case .connectionFailed, .protocolError: return false
        }
    }

    private func rememberKnownCameraAfterFirstDownload(from ipAddress: String, identity: SonyCameraIdentity) {
        guard !didRememberKnownCameraDuringCurrentTransfer else { return }

        didRememberKnownCameraDuringCurrentTransfer = true
        manualIPAddress = ipAddress
        rememberKnownCamera(fromIPAddress: ipAddress, identity: identity, sourceUSN: knownCamera?.usn, emitLog: true)
        markRegistrationComplete(reason: "Saved this camera as your Known Camera after the first transferred file.")
    }

    private func rememberSuccessfulTransfer(from ipAddress: String, outcome: SonyTransferResult, emitLog: Bool) {
        manualIPAddress = ipAddress
        rememberKnownCamera(fromIPAddress: ipAddress, identity: outcome.cameraIdentity, sourceUSN: knownCamera?.usn, emitLog: emitLog)
        markRegistrationComplete(reason: "This camera can now transfer wirelessly.")
    }

    private func rememberKnownCamera(from event: SSDPDiscoveryEvent, fallbackIdentity: SonyCameraIdentity?, lastSeenAt: Date) {
        let current = knownCamera
        knownCamera = KnownCameraRecord(
            ipAddress: event.sourceAddress,
            macAddress: event.sourceMACAddress ?? current?.macAddress,
            usn: event.usn ?? current?.usn,
            modelHint: fallbackIdentity?.modelHint ?? Self.modelHint(from: event) ?? current?.modelHint,
            cameraName: fallbackIdentity?.cameraName ?? current?.cameraName,
            cameraGUID: fallbackIdentity?.cameraGUID ?? current?.cameraGUID,
            lastSeenAt: lastSeenAt
        )
    }

    private func rememberKnownCamera(fromIPAddress ipAddress: String, identity: SonyCameraIdentity, sourceUSN: String?, emitLog: Bool) {
        let current = knownCamera
        knownCamera = KnownCameraRecord(
            ipAddress: ipAddress,
            macAddress: NetworkIdentity.lookupMACAddress(for: ipAddress) ?? current?.macAddress,
            usn: sourceUSN ?? current?.usn,
            modelHint: identity.modelHint ?? current?.modelHint,
            cameraName: identity.cameraName ?? current?.cameraName,
            cameraGUID: identity.cameraGUID ?? current?.cameraGUID,
            lastSeenAt: Date()
        )

        if emitLog {
            appendLog("Remembered \(knownCameraTitle) as your Known Camera.")
        }
    }

    private func markRegistrationComplete(reason: String) {
        let wasComplete = isRegistrationComplete
        isRegistrationComplete = true
        if !wasComplete {
            appendLog(reason)
        }
        applyBasicModeAutomation()
    }

    private func updateAutomaticTransferMonitoring() {
        let shouldMonitor = isAutomaticTransferMonitoring
        let wasMonitoring = automaticTransferTimer != nil

        if shouldMonitor {
            if !wasMonitoring {
                let timer = DispatchSource.makeTimerSource(queue: .main)
                timer.schedule(deadline: .now() + 2, repeating: 10)
                timer.setEventHandler { [weak self] in
                    self?.probeKnownCameraIfNeeded(trigger: "automatic background check")
                }
                automaticTransferTimer = timer
                timer.resume()

                appendLog("Automatic transfer is active. The app will keep checking for your known camera every 10 seconds.")
            }

            isManualReceiverActive = false
            applyReceiverWaitingState()
            refreshDiscoveryListener()
            probeKnownCameraIfNeeded(trigger: wasMonitoring ? "automatic background check" : "automatic startup check")
            return
        }

        if wasMonitoring {
            automaticTransferTimer?.cancel()
            automaticTransferTimer = nil
            cancelAutomaticTransferScheduling()
            appendLog("Automatic transfer is paused.")
        }

        isProbingKnownCamera = false
        isCameraFound = false
        lastKnownCameraAdvertisementAt = nil
        applyReceiverWaitingState()
        refreshDiscoveryListener()
    }

    private func probeKnownCameraIfNeeded(trigger: String) {
        guard autoTransferEnabled, isAutomaticTransferAvailable else { return }
        guard !isTransferring else { return }
        guard let knownCamera else { return }
        guard let lastKnownCameraAdvertisementAt else {
            if isCameraFound {
                isCameraFound = false
                applyReceiverWaitingState()
                refreshDiscoveryListener()
            }
            return
        }

        let now = Date()
        guard now.timeIntervalSince(lastKnownCameraAdvertisementAt) <= Self.automaticTransferAdvertisementWindow else {
            isWaitingForNewCameraSession = false
            if isCameraFound {
                isCameraFound = false
                applyReceiverWaitingState()
                refreshDiscoveryListener()
            }
            cancelAutomaticTransferScheduling()
            return
        }

        isCameraFound = true
        lastDetectedIP = knownCamera.ipAddress
        manualIPAddress = knownCamera.ipAddress
        receiverDetailText = "\(knownCameraTitle) at \(knownCamera.ipAddress)"
        refreshDiscoveryListener()
        scheduleAutomaticTransfer(
            from: knownCamera.ipAddress,
            reason: trigger,
            earliestStart: lastKnownCameraAdvertisementAt.addingTimeInterval(Self.automaticTransferWarmupDelay)
        )
    }

    private func refreshDiscoveryListener(startLog: String? = nil, stopLog: String? = nil) {
        let shouldListen = isManualReceiverActive || isAutomaticTransferMonitoring

        if shouldListen {
            guard !isListening else { return }

            probedAddresses = []
            isConfirmingDetectedCamera = false

            do {
                try listener.start()
                isListening = true
                if let startLog {
                    appendLog(startLog)
                }
            } catch {
                appendLog("Failed to start the receiver: \(error.localizedDescription)")
            }
            return
        }

        guard isListening else { return }
        listener.stop()
        isListening = false
        isConfirmingDetectedCamera = false
        probedAddresses = []
        if let stopLog {
            appendLog(stopLog)
        }
    }

    private func applyReceiverWaitingState() {
        if isCameraFound, let knownCamera {
            receiverDetailText = "\(knownCameraTitle) at \(knownCamera.ipAddress)"
            return
        }

        if isManualReceiverActive {
            receiverDetailText = Self.receiverScanningText
            return
        }

        if isAutomaticTransferMonitoring {
            receiverDetailText = Self.receiverAutomaticText
            return
        }

        receiverDetailText = Self.receiverIdleText
    }

    private func scheduleAutomaticTransfer(from ipAddress: String, reason: String, earliestStart: Date) {
        guard autoTransferEnabled, isAutomaticTransferAvailable else { return }
        guard !isTransferring else { return }
        guard knownCamera?.ipAddress == ipAddress else { return }
        guard pendingAutomaticTransferWorkItem == nil else { return }

        let retryGate = automaticTransferLastAttemptAt?.addingTimeInterval(Self.automaticTransferRetrySpacing) ?? .distantPast
        let scheduledStart = max(earliestStart, retryGate)
        let delay = max(0, scheduledStart.timeIntervalSinceNow)
        let workItem = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.pendingAutomaticTransferWorkItem = nil
                guard self.autoTransferEnabled, self.isAutomaticTransferAvailable else { return }
                guard !self.isTransferring else { return }
                guard self.knownCamera?.ipAddress == ipAddress else { return }
                guard let lastKnownCameraAdvertisementAt = self.lastKnownCameraAdvertisementAt else { return }
                guard Date().timeIntervalSince(lastKnownCameraAdvertisementAt) <= Self.automaticTransferAdvertisementWindow else {
                    self.isCameraFound = false
                    self.applyReceiverWaitingState()
                    self.refreshDiscoveryListener()
                    return
                }

                self.automaticTransferLastAttemptAt = Date()
                self.startTransfer(from: ipAddress, reason: reason)
            }
        }

        pendingAutomaticTransferWorkItem = workItem
        if delay > 0.25 {
            appendLog("Known camera is preparing on Wi-Fi. Starting automatic transfer shortly.")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func cancelAutomaticTransferScheduling() {
        pendingAutomaticTransferWorkItem?.cancel()
        pendingAutomaticTransferWorkItem = nil
    }

    private func appendLog(_ message: String) {
        logs.append(LogLine(message: message))
        if logs.count > 250 {
            logs.removeFirst(logs.count - 250)
        }
    }

    private func refreshStatusTexts() {
        knownCameraDescription = Self.describeKnownCamera(knownCamera, registrationComplete: isRegistrationComplete)

        if knownCamera != nil {
            registrationStatusText = "This camera is already remembered."
        } else if !isRegistrationComplete {
            registrationStatusText = "Pair once over USB if needed."
        } else {
            registrationStatusText = "Run one manual transfer to save this camera."
        }
    }

    private static func defaultDestinationPath() -> String {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path ?? NSHomeDirectory()
    }

    private func matchesKnownCamera(_ event: SSDPDiscoveryEvent) -> Bool {
        guard let knownCamera else { return false }
        if let knownMAC = knownCamera.macAddress, let sourceMAC = event.sourceMACAddress {
            return knownMAC.caseInsensitiveCompare(sourceMAC) == .orderedSame
        }
        if let knownUSN = knownCamera.usn, let eventUSN = event.usn {
            return knownUSN == eventUSN
        }
        return knownCamera.ipAddress == event.sourceAddress
    }

    private func persistKnownCamera() {
        if let knownCamera, let data = try? JSONEncoder().encode(knownCamera) {
            UserDefaults.standard.set(data, forKey: Keys.knownCamera)
        } else {
            UserDefaults.standard.removeObject(forKey: Keys.knownCamera)
        }
    }

    private static func loadKnownCamera() -> KnownCameraRecord? {
        guard let data = UserDefaults.standard.data(forKey: Keys.knownCamera) else { return nil }
        return try? JSONDecoder().decode(KnownCameraRecord.self, from: data)
    }

    private static func describeKnownCamera(_ camera: KnownCameraRecord?, registrationComplete: Bool) -> String {
        guard let camera else {
            return registrationComplete
                ? "No remembered camera yet. Run one manual transfer to save it."
                : "No remembered camera yet. Complete the USB step, then run one manual transfer."
        }

        let name = cameraDisplayName(for: camera) ?? "Sony camera"
        if let macAddress = camera.macAddress {
            return "\(name) at \(camera.ipAddress) (\(macAddress))"
        }
        return "\(name) at \(camera.ipAddress)"
    }

    private static func cameraDisplayName(for camera: KnownCameraRecord?) -> String? {
        guard let rawName = camera?.cameraName ?? camera?.modelHint else { return nil }
        return cameraDisplayName(from: rawName)
    }

    private static func cameraDisplayName(from rawName: String?) -> String? {
        guard let rawName else { return nil }
        let normalized = rawName.uppercased()

        if normalized.contains("ILCE-") || normalized.contains("SONY") {
            return "Sony camera"
        }

        if rawName.range(of: #"^A\d{3,4}$"#, options: .regularExpression) != nil {
            return "Sony camera"
        }

        return rawName
    }

    private static func modelHint(from event: SSDPDiscoveryEvent) -> String? {
        let candidates = [event.server, event.usn, event.nt, event.summary]
        for candidate in candidates.compactMap({ $0 }) {
            if candidate.localizedCaseInsensitiveContains("ILCE") || candidate.localizedCaseInsensitiveContains("SONY") {
                return "Sony camera"
            }
        }
        return event.isLikelySony ? "Sony camera" : nil
    }

    private func cameraDisplayName(for event: SSDPDiscoveryEvent) -> String {
        if let rememberedName = Self.cameraDisplayName(for: knownCamera) {
            return rememberedName
        }
        if let eventName = Self.cameraDisplayName(from: Self.modelHint(from: event)) {
            return eventName
        }
        return "Sony camera"
    }

    private static func describeProgress(_ snapshot: TransferProgressSnapshot) -> String {
        switch snapshot.phase {
        case .idle:
            return ""
        case .connecting:
            return "Connecting to camera…"
        case .preparing:
            return "Preparing destination…"
        case .listing:
            return snapshot.totalFiles > 0 ? "Found \(snapshot.totalFiles) media file(s)." : "Listing files…"
        case .transferring:
            let total = snapshot.totalFiles == 0 ? "?" : "\(snapshot.totalFiles)"
            let current = snapshot.currentFileName.isEmpty ? "" : " Current: \(snapshot.currentFileName)"
            return "Transferred \(snapshot.completedFiles) / \(total).\(current)"
        case .finished:
            return "Transfer finished."
        }
    }

    private static let receiverIdleText = "Automatic transfer is off."
    private static let receiverScanningText = "Scanning your local network for the camera…"
    private static let receiverAutomaticText = "Automatic transfer is watching for your saved camera every 10 seconds."
    private static let automaticTransferWarmupDelay: TimeInterval = 2.5
    private static let automaticTransferAdvertisementWindow: TimeInterval = 20
    private static let automaticTransferRetrySpacing: TimeInterval = 8

    private enum Keys {
        static let destinationPath = "destinationPath"
        static let manualIPAddress = "manualIPAddress"
        static let autoTransferEnabled = "autoTransferEnabled"
        static let isRegistrationComplete = "isRegistrationComplete"
        static let knownCamera = "knownCamera"
        static let isAdvancedMode = "isAdvancedMode"
        static let organizeByDate = "organizeByDate"
        static let newestFirst = "newestFirst"
    }
}

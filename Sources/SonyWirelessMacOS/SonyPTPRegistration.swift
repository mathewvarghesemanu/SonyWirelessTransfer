import Foundation
import ImageCaptureCore

/// Registers this Mac as a "Send to Computer" destination over USB using Sony's
/// vendor PTP message channel (camera USB Connection set to MTP / PTP).
///
/// Protocol (reverse engineered from Sony's Wireless Auto Import helper):
/// - 0x9280 (param 4) sends a message to the camera. Data phase:
///   u32 bodySize, u16 commandID, u16 0, 8 reserved bytes, then the body.
/// - 0x9281 (param 4) fetches the camera's reply to the last message.
/// - commandID 7 reads the registered host table, commandID 8 registers a host.
///   Register body: u8 index, 160 byte UTF-16LE host name, u32 0x10, 16 byte GUID.
///
/// The GUID must match the PTP/IP initiator GUID used for the Wi-Fi transfer.
/// This works on current macOS because ImageCaptureCore lets ordinary apps send
/// PTP pass-through commands, unlike raw USB Mass Storage access.
@MainActor
final class SonyPTPRegistrar: NSObject, ICDeviceBrowserDelegate, ICCameraDeviceDelegate {
    enum Failure: LocalizedError {
        case noCamera
        case openSession(String)
        case unsupported
        case rejected(String)
        case cameraRemoved
        case cancelled

        var errorDescription: String? {
            switch self {
            case .noCamera:
                return "No Sony camera found in MTP mode."
            case .openSession(let message):
                return "Could not open the camera over USB: \(message). Quit Photos or Image Capture and try again."
            case .unsupported:
                return "This camera does not support Sony PTP pairing."
            case .rejected(let message):
                return "The camera rejected the registration: \(message)"
            case .cameraRemoved:
                return "The camera was disconnected during registration."
            case .cancelled:
                return "Registration was cancelled."
            }
        }
    }

    static let sonyVendorID = 0x054c
    private static let sendMessage: UInt16 = 0x9280
    private static let getReply: UInt16 = 0x9281
    private static let responseOK: UInt16 = 0x2001
    private static let responseBusy: UInt16 = 0x2019

    private let guid: Data
    private let hostName: String
    private let searchTimeout: TimeInterval
    private let browser = ICDeviceBrowser()
    private var camera: ICCameraDevice?
    private var transactionID: UInt32 = 1
    private var finished = false
    private var completion: ((Result<String, Error>) -> Void)?
    private var log: [String] = []
    /// Called once a Sony camera shows up over USB, before pairing starts.
    var onCameraFound: (() -> Void)?

    /// Pass `.infinity` as `searchTimeout` to wait until a camera is plugged in.
    init(guid: Data, hostName: String, searchTimeout: TimeInterval = 8) {
        self.guid = guid
        self.hostName = hostName
        self.searchTimeout = searchTimeout
    }

    func register(completion: @escaping (Result<String, Error>) -> Void) {
        self.completion = completion
        browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(
            rawValue: ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue
        )!
        browser.start()
        guard searchTimeout.isFinite else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + searchTimeout) { [weak self] in
            guard let self, self.camera == nil else { return }
            self.finish(.failure(Failure.noCamera))
        }
    }

    func cancel() {
        finish(.failure(Failure.cancelled))
    }

    // MARK: - Flow

    private func run() {
        send(0x1001, out: nil) { [weak self] data, _ in
            guard let self else { return }
            guard Self.deviceInfoSupportsPairing(data) else {
                self.finish(.failure(Failure.unsupported))
                return
            }
            self.log.append("Camera supports Sony PTP pairing.")
            self.send(Self.sendMessage, params: [4], out: self.registrationPayload()) { [weak self] _, rc in
                guard let self else { return }
                guard rc == Self.responseOK else {
                    self.finish(.failure(Failure.rejected(String(format: "response 0x%04x", rc))))
                    return
                }
                self.fetchReply(tries: 10) { [weak self] reply, rc in
                    guard let self else { return }
                    guard rc == Self.responseOK, reply.count >= 8, reply[reply.startIndex + 4] == 8 else {
                        self.finish(.failure(Failure.rejected(String(format: "reply 0x%04x", rc))))
                        return
                    }
                    self.verify()
                }
            }
        }
    }

    private func verify() {
        let query = Data(Self.le32(0) + Self.le16(7) + Self.le16(0) + [UInt8](repeating: 0, count: 9))
        send(Self.sendMessage, params: [4], out: query) { [weak self] _, _ in
            self?.fetchReply(tries: 10) { [weak self] reply, rc in
                guard let self else { return }
                if rc == Self.responseOK, reply.range(of: self.guid) != nil {
                    self.log.append("Camera now lists this Mac as \"\(self.hostName)\".")
                } else {
                    self.log.append("Registration sent; the camera did not echo it back for verification.")
                }
                self.finish(.success(self.log.joined(separator: "\n")))
            }
        }
    }

    private func fetchReply(tries: Int, _ next: @escaping @MainActor @Sendable (Data, UInt16) -> Void) {
        send(Self.getReply, params: [4], out: nil) { [weak self] data, rc in
            if rc == Self.responseBusy, tries > 1 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    self?.fetchReply(tries: tries - 1, next)
                }
            } else {
                next(data, rc)
            }
        }
    }

    private func send(_ opcode: UInt16, params: [UInt32] = [], out: Data?, _ next: @escaping @MainActor @Sendable (Data, UInt16) -> Void) {
        guard let camera, !finished else { return }
        var command = Self.le32(UInt32(12 + 4 * params.count)) + Self.le16(1) + Self.le16(opcode) + Self.le32(transactionID)
        transactionID += 1
        for parameter in params { command += Self.le32(parameter) }

        camera.requestSendPTPCommand(Data(command), outData: out) { data, response, error in
            let code: UInt16 = response.count >= 8 ? Self.u16(response, 6) : 0
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let error, code == 0 {
                    self.finish(.failure(Failure.rejected(error.localizedDescription)))
                    return
                }
                next(data, code)
            }
        }
    }

    private func finish(_ result: Result<String, Error>) {
        guard !finished else { return }
        finished = true
        browser.stop()
        camera?.requestCloseSession()
        completion?(result)
        completion = nil
    }

    // MARK: - Payloads

    private func registrationPayload() -> Data {
        var body: [UInt8] = [0]
        var name = [UInt8](repeating: 0, count: 160)
        for (index, unit) in hostName.utf16.prefix(79).enumerated() {
            name[2 * index] = UInt8(unit & 0xff)
            name[2 * index + 1] = UInt8(unit >> 8)
        }
        body += name
        body += Self.le32(0x10)
        body += [UInt8](guid)
        let header = Self.le32(UInt32(body.count)) + Self.le16(8) + Self.le16(0) + [UInt8](repeating: 0, count: 8)
        return Data(header + body)
    }

    private static func deviceInfoSupportsPairing(_ data: Data) -> Bool {
        // Parse the standard PTP DeviceInfo dataset up to OperationsSupported.
        var offset = 8
        func skipString() -> Bool {
            guard offset < data.count else { return false }
            offset += 1 + 2 * Int(data[data.startIndex + offset])
            return offset <= data.count
        }
        guard skipString() else { return false }
        offset += 2
        guard offset + 4 <= data.count else { return false }
        let count = Int(u32(data, offset))
        offset += 4
        guard offset + 2 * count <= data.count else { return false }
        let ops = Set((0..<count).map { u16(data, offset + 2 * $0) })
        return ops.contains(sendMessage) && ops.contains(getReply)
    }

    private static func le16(_ value: UInt16) -> [UInt8] { [UInt8(value & 0xff), UInt8(value >> 8)] }
    private static func le32(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8((value >> (8 * UInt32($0))) & 0xff) } }
    private nonisolated static func u16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[data.startIndex + offset]) | UInt16(data[data.startIndex + offset + 1]) << 8
    }
    private static func u32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(u16(data, offset)) | UInt32(u16(data, offset + 2)) << 16
    }

    // MARK: - ICDeviceBrowserDelegate

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        nonisolated(unsafe) let device = device
        MainActor.assumeIsolated {
            guard camera == nil, !finished, device.usbVendorID == Self.sonyVendorID,
                  let cameraDevice = device as? ICCameraDevice else { return }
            camera = cameraDevice
            log.append("Found \(device.name ?? "Sony camera") over USB (MTP).")
            onCameraFound?()
            cameraDevice.delegate = self
            cameraDevice.requestOpenSession()
        }
    }

    nonisolated func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {}

    // MARK: - ICDeviceDelegate / ICCameraDeviceDelegate

    nonisolated func didRemove(_ device: ICDevice) {
        MainActor.assumeIsolated { finish(.failure(Failure.cameraRemoved)) }
    }

    nonisolated func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        MainActor.assumeIsolated {
            if let error {
                finish(.failure(Failure.openSession(error.localizedDescription)))
            } else {
                run()
            }
        }
    }

    nonisolated func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {}
    nonisolated func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    nonisolated func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    nonisolated func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    nonisolated func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    nonisolated func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
}

// Standalone diagnostic: pairs a Sony camera (USB Connection = MTP) over PTP.
// Build: swiftc -O tools/sony-ptp-register.swift -o sony-ptp-register
// Run: ./sony-ptp-register           (read-only: checks support, reads host table)
//      ./sony-ptp-register --write   (registers host "Mac" with the app GUID)

import Foundation
import ImageCaptureCore

setvbuf(stdout, nil, _IONBF, 0)

let args = CommandLine.arguments
let doWrite = args.contains("--write")
let guidMode16 = !args.contains("--guid8")
let hostName = (args.firstIndex(of: "-n").map { args[$0 + 1] }) ?? "Mac"

let guid: [UInt8] = [0xff, 0xff, 0x52, 0x54, 0x00, 0xb6, 0xfd, 0xa9,
                     0xff, 0xff, 0x52, 0x3c, 0x28, 0x07, 0xa9, 0x3a]

func hex(_ d: Data, max: Int = 400) -> String {
    d.prefix(max).map { String(format: "%02x", $0) }.joined(separator: " ")
}
func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xff), UInt8(v >> 8)] }
func le32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8((v >> (8 * UInt32($0))) & 0xff) } }

var tid: UInt32 = 1
func command(_ op: UInt16, _ params: [UInt32]) -> Data {
    var b: [UInt8] = []
    b += le32(UInt32(12 + 4 * params.count))
    b += le16(1)
    b += le16(op)
    b += le32(tid); tid += 1
    for p in params { b += le32(p) }
    return Data(b)
}
func registrationPayload() -> Data {
    var body: [UInt8] = [0]                       // host index
    var name = [UInt8](repeating: 0, count: 160)  // UTF-16LE host name
    let u = Array(hostName.utf16.prefix(79))
    for (i, c) in u.enumerated() { name[2 * i] = UInt8(c & 0xff); name[2 * i + 1] = UInt8(c >> 8) }
    body += name
    body += le32(0x10)
    body += guidMode16 ? guid : Array(guid.prefix(8))
    var out: [UInt8] = le32(UInt32(body.count)) + le16(8) + le16(0) + [UInt8](repeating: 0, count: 8)
    out += body
    return Data(out)
}

func u16(_ d: Data, _ o: Int) -> UInt16 { UInt16(d[d.startIndex + o]) | UInt16(d[d.startIndex + o + 1]) << 8 }
func u32(_ d: Data, _ o: Int) -> UInt32 { UInt32(u16(d, o)) | UInt32(u16(d, o + 2)) << 16 }

final class Probe: NSObject, ICDeviceBrowserDelegate, ICCameraDeviceDelegate {
    let browser = ICDeviceBrowser()
    var camera: ICCameraDevice?

    func start() {
        browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue:
            ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue)!
        browser.start()
        print("Browsing for cameras...")
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        print("Found: \(device.name ?? "?") vid=\(String(format: "%04x", device.usbVendorID)) pid=\(String(format: "%04x", device.usbProductID)) transport=\(device.transportType ?? "?")")
        guard device.usbVendorID == 0x054c, let cam = device as? ICCameraDevice, camera == nil else { return }
        camera = cam
        cam.delegate = self
        cam.requestOpenSession()
    }
    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {}
    func didRemove(_ device: ICDevice) { print("Device removed"); exit(4) }
    func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        if let error { print("ERROR open session: \(error)"); exit(5) }
        print("Session open.")
        run()
    }
    func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {}
    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: Error?) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}

    func send(_ name: String, _ op: UInt16, _ params: [UInt32], out: Data? = nil, _ next: @escaping (Data, UInt16) -> Void) {
        let cmd = command(op, params)
        print("-> \(name) op=\(String(format: "0x%04x", op)) params=\(params) outData=\(out?.count ?? 0)B")
        camera!.requestSendPTPCommand(cmd, outData: out) { data, response, error in
            if let error { print("   error: \(error)") }
            let rc: UInt16 = response.count >= 8 ? u16(response, 6) : 0
            print("   response=\(String(format: "0x%04x", rc)) (\(hex(response)))  data=\(data.count)B")
            next(data, rc)
        }
    }

    func run() {
        send("GetDeviceInfo", 0x1001, []) { data, _ in
            self.parseDeviceInfo(data)
            let q = Data(le32(0) + le16(7) + le16(0) + [UInt8](repeating: 0, count: 9))
            self.send("Msg cmd7 (net info)", 0x9280, [4], out: q) { _, rc in
                self.readHost(tries: 10) { data, rc in
                    guard doWrite else { print("Read-only run done."); exit(0) }
                    let payload = registrationPayload()
                    print("   payload(\(payload.count)B): \(hex(payload))")
                    self.send("RegisterHost(0x9280 cmd8)", 0x9280, [4], out: payload) { _, rc in
                        self.readHost(tries: 10) { data, rc2 in
                            print(rc == 0x2001 && rc2 == 0x2001 ? "REGISTER OK" : "REGISTER FAILED")
                            exit(rc == 0x2001 && rc2 == 0x2001 ? 0 : 1)
                        }
                    }
                }
            }
        }
    }

    func readHost(tries: Int, _ next: @escaping (Data, UInt16) -> Void) {
        send("GetRegisteredHost(0x9281)", 0x9281, [4]) { data, rc in
            print("   data: \(hex(data))")
            if rc == 0x2019 && tries > 1 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.readHost(tries: tries - 1, next) }
            } else { next(data, rc) }
        }
    }

    func parseDeviceInfo(_ d: Data) {
        guard d.count > 12 else { return }
        var o = 8 // skip std version(2), vendor ext id(4), vendor ext version(2)
        func pstr() -> String {
            let n = Int(d[d.startIndex + o]); o += 1
            var s: [UInt16] = []
            for i in 0..<n { s.append(u16(d, o + 2 * i)) }
            o += 2 * n
            return String(utf16CodeUnits: s.filter { $0 != 0 }, count: s.filter { $0 != 0 }.count)
        }
        func arr16() -> [UInt16] {
            let n = Int(u32(d, o)); o += 4
            let r = (0..<n).map { u16(d, o + 2 * $0) }; o += 2 * n; return r
        }
        print("   vendorExt=\(String(format: "0x%08x", u32(d, 2))) desc=\(pstr())")
        o += 2 // functional mode
        let ops = arr16()
        let vendorOps = ops.filter { $0 >= 0x9000 }.map { String(format: "%04x", $0) }
        print("   vendor ops: \(vendorOps.joined(separator: " "))")
        print("   supports 0x9280: \(ops.contains(0x9280))  0x9281: \(ops.contains(0x9281))")
    }
}

let probe = Probe()
probe.start()
DispatchQueue.main.asyncAfter(deadline: .now() + 90) {
    if probe.camera == nil { print("ERROR: No Sony camera found. Set USB Connection to MTP, plug in, turn on.") }
    else { print("ERROR: timed out") }
    exit(2)
}
RunLoop.main.run()

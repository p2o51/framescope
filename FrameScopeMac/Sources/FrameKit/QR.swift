//! Wireless-debugging QR pairing: build the `WIFI:T:ADB;…` payload Android's
//! "Pair device with QR code" screen expects, and render it to an image.
//! Port of `src-tauri/src/qr.rs`.
//!
//! The phone scans the QR, learns the service name + password, then advertises
//! an `_adb-tls-pairing._tcp` mDNS service that the host discovers and pairs
//! with (see `ADB.qrPairPoll`).

import CoreImage
import CoreGraphics
import Foundation

public enum QR {

    public static func generate() -> QrPairInfo {
        var buf = [UInt8](repeating: 0, count: 16)
        for i in buf.indices { buf[i] = UInt8.random(in: UInt8.min...UInt8.max) }
        let hex = buf.map { String(format: "%02x", $0) }.joined()

        let service = "FrameScope-" + String(hex.prefix(8))
        let password = String(hex.dropFirst(8).prefix(12))
        let payload = "WIFI:T:ADB;S:\(service);P:\(password);;"

        return QrPairInfo(service: service, password: password, payload: payload)
    }

    /// Render a payload to a crisp black-on-white QR bitmap.
    /// `scale` is the pixel size of one QR module.
    public static func image(for payload: String, scale: CGFloat = 8) -> CGImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(payload.utf8), forKey: "inputMessage")
        // Medium correction, matching the Rust `qrcode` crate's default.
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let out = filter.outputImage else { return nil }
        let scaled = out.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return CIContext().createCGImage(scaled, from: scaled.extent)
    }
}

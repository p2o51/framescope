//! Wireless-debugging QR pairing: build the `WIFI:T:ADB;…` payload Android's
//! "Pair device with QR code" screen expects, and render it to an SVG.
//!
//! The phone scans the QR, learns the service name + password, then advertises
//! an `_adb-tls-pairing._tcp` mDNS service that the host discovers and pairs
//! with (see `adb::qr_pair_poll`).

use crate::model::QrPairInfo;
use qrcode::render::svg;
use qrcode::QrCode;

pub fn generate() -> Result<QrPairInfo, String> {
    let mut buf = [0u8; 16];
    getrandom::getrandom(&mut buf).map_err(|e| format!("rng failed: {e}"))?;
    let hex: String = buf.iter().map(|b| format!("{b:02x}")).collect();

    let service = format!("FrameScope-{}", &hex[0..8]);
    let password = hex[8..20].to_string();
    let payload = format!("WIFI:T:ADB;S:{service};P:{password};;");

    let code = QrCode::new(payload.as_bytes()).map_err(|e| e.to_string())?;
    let qr_svg = code
        .render::<svg::Color>()
        .min_dimensions(240, 240)
        .quiet_zone(true)
        .dark_color(svg::Color("#0a0f1c"))
        .light_color(svg::Color("#ffffff"))
        .build();

    Ok(QrPairInfo {
        service,
        password,
        qr_svg,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn builds_svg_payload() {
        let info = generate().unwrap();
        assert!(info.qr_svg.contains("<svg"));
        assert!(info.service.starts_with("FrameScope-"));
        assert_eq!(info.password.len(), 12);
        // two independent codes should differ
        assert_ne!(generate().unwrap().password, info.password);
    }
}

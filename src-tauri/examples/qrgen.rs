//! Print a sample pairing QR as SVG (same rendering the app uses), for the
//! static UI preview. Run: cargo run --example qrgen
use qrcode::render::svg;
use qrcode::QrCode;

fn main() {
    let payload = "WIFI:T:ADB;S:FrameScope-a1b2c3d4;P:e5f6a7b8c9d0;;";
    let code = QrCode::new(payload.as_bytes()).unwrap();
    let s = code
        .render::<svg::Color>()
        .min_dimensions(240, 240)
        .quiet_zone(true)
        .dark_color(svg::Color("#0a0f1c"))
        .light_color(svg::Color("#ffffff"))
        .build();
    println!("{s}");
}

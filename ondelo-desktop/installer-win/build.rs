use std::env;
use std::fs;
use std::path::Path;

fn encode_base64(input: &[u8]) -> String {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity((input.len() + 2) / 3 * 4);
    for chunk in input.chunks(3) {
        let b0 = chunk[0] as u32;
        let b1 = if chunk.len() > 1 { chunk[1] as u32 } else { 0 };
        let b2 = if chunk.len() > 2 { chunk[2] as u32 } else { 0 };
        let n = (b0 << 16) | (b1 << 8) | b2;
        out.push(TABLE[((n >> 18) & 63) as usize] as char);
        out.push(TABLE[((n >> 12) & 63) as usize] as char);
        if chunk.len() > 1 {
            out.push(TABLE[((n >> 6) & 63) as usize] as char);
        } else {
            out.push('=');
        }
        if chunk.len() > 2 {
            out.push(TABLE[(n & 63) as usize] as char);
        } else {
            out.push('=');
        }
    }
    out
}

fn main() {
    let icon_ico = Path::new("../src/main/resources/icon.ico");
    let icon_png = Path::new("../src/main/resources/icon.png");

    println!("cargo:rerun-if-changed=../src/main/resources/icon.ico");
    println!("cargo:rerun-if-changed=../src/main/resources/icon.png");
    println!("cargo:rerun-if-changed=src/ui.html");

    if icon_ico.is_file() {
        let mut res = winres::WindowsResource::new();
        res.set_icon(icon_ico.to_str().unwrap());
        res.set("ProductName", "Ondelo");
        res.set("FileDescription", "Ondelo Desktop Installer");
        res.set("CompanyName", "gamadev09");
        res.set("LegalCopyright", "Copyright (c) gamadev09");
        let _ = res.compile();
    }

    let out_dir = env::var("OUT_DIR").unwrap();
    let png_bytes = fs::read(icon_png).unwrap_or_default();
    let b64 = encode_base64(&png_bytes);
    fs::write(Path::new(&out_dir).join("icon_b64.txt"), b64).unwrap();
}

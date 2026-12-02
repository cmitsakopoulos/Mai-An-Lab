//! QR codes for pairing (plan step A2): the Mac draws one, the phone reads
//! it from the camera. Both live here so neither app needs a QR library of
//! its own, and the phone needs no Google Play services or ML Kit.

use qrcode::{Color, EcLevel, QrCode};

/// `text` as an SVG QR code (dark modules on white, with the standard
/// four-module quiet zone), scaled by the page.
pub fn svg(text: &str) -> Result<String, String> {
    let code = QrCode::with_error_correction_level(text.as_bytes(), EcLevel::M)
        .map_err(|e| format!("qr: {e}"))?;
    let w = code.width();
    let colors = code.to_colors();
    let size = w + 8;
    let mut path = String::new();
    for y in 0..w {
        let mut x = 0;
        while x < w {
            if colors[y * w + x] == Color::Dark {
                let start = x;
                while x < w && colors[y * w + x] == Color::Dark {
                    x += 1;
                }
                path.push_str(&format!("M{} {}h{}v1h-{}z", start + 4, y + 4, x - start, x - start));
            } else {
                x += 1;
            }
        }
    }
    Ok(format!(
        "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 {size} {size}\" \
         shape-rendering=\"crispEdges\"><rect width=\"{size}\" height=\"{size}\" \
         fill=\"#fff\"/><path fill=\"#000\" d=\"{path}\"/></svg>"
    ))
}

/// The text of the first QR code found in a greyscale image (a camera
/// frame's luminance plane: `stride` bytes per row), or None.
pub fn scan(luma: &[u8], width: usize, height: usize, stride: usize) -> Option<String> {
    if width == 0 || height == 0 || stride < width || luma.len() < stride * (height - 1) + width {
        return None;
    }
    let mut img =
        rqrr::PreparedImage::prepare_from_greyscale(width, height, |x, y| luma[y * stride + x]);
    for grid in img.detect_grids() {
        if let Ok((_, text)) = grid.decode() {
            return Some(text);
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Draw `text` with the encoder, then read it back with the scanner,
    /// at 4 pixels per module, inverted rows included via the stride.
    #[test]
    fn round_trip() {
        let text = "maian://pair?v=1&id=abc&s=0123456789abcdef";
        let code = QrCode::with_error_correction_level(text.as_bytes(), EcLevel::M).unwrap();
        let w = code.width();
        let colors = code.to_colors();
        let scale = 4;
        let size = (w + 8) * scale;
        let stride = size + 16;
        let mut img = vec![255u8; stride * size];
        for y in 0..size {
            for x in 0..size {
                let (mx, my) = (x / scale, y / scale);
                if (4..w + 4).contains(&mx)
                    && (4..w + 4).contains(&my)
                    && colors[(my - 4) * w + (mx - 4)] == Color::Dark
                {
                    img[y * stride + x] = 0;
                }
            }
        }
        assert_eq!(scan(&img, size, size, stride).as_deref(), Some(text));
        assert_eq!(scan(&vec![255u8; 100 * 100], 100, 100, 100), None);
        assert_eq!(scan(&[0u8; 10], 100, 100, 100), None);
        let s = svg(text).unwrap();
        assert!(s.starts_with("<svg") && s.contains("<path"));
    }
}

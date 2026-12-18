//! `file://` URI encoding and decoding.

use std::path::{Path, PathBuf};

/// `file://` URI for a filesystem path, percent-encoding bytes outside the
/// URL-safe set (including spaces and non-ASCII UTF-8 bytes).
pub fn file_uri(path: &Path) -> String {
    let mut text = path.to_string_lossy().replace('\\', "/");
    if !text.starts_with('/') {
        text.insert(0, '/');
    }
    let mut uri = "file://".to_string();
    for b in text.bytes() {
        if b.is_ascii_alphanumeric() || b"/-._~:".contains(&b) {
            uri.push(b as char);
        } else {
            uri.push_str(&format!("%{b:02X}"));
        }
    }
    uri
}

/// Decode a `file://` URI back into a path.
pub fn uri_path(uri: &str) -> Option<PathBuf> {
    let text = uri.strip_prefix("file://")?;
    if !text.starts_with('/') {
        return None;
    }
    let mut out = Vec::new();
    let mut bytes = text.bytes();
    while let Some(c) = bytes.next() {
        if c == b'%' {
            let high = bytes.next()?;
            let low = bytes.next()?;
            out.push((high as char).to_digit(16)? as u8 * 16 + (low as char).to_digit(16)? as u8);
        } else {
            out.push(c);
        }
    }
    let path = String::from_utf8(out).ok()?;
    #[cfg(windows)]
    let path = if path.as_bytes().get(2) == Some(&b':') {
        path[1..].to_string()
    } else {
        path
    };
    Some(path.into())
}

//! Bounded wire format shared by native clients and the desktop daemon.
use anyhow::{Result, ensure};
use prost::Message;

include!(concat!(env!("OUT_DIR"), "/cliport.v1.rs"));

pub const ALPN: &[u8] = b"cliport/1";
pub const TEXT: &str = "text/plain";
pub const HTML: &str = "text/html";
pub const PNG: &str = "image/png";
pub const MAX_TEXT: usize = 1024 * 1024;
pub const MAX_IMAGE: usize = 12 * 1024 * 1024;
pub const MAX_FRAME: usize = MAX_IMAGE + 1024;
pub const MAX_FILE: u64 = 512 * 1024 * 1024;
pub const MAX_CLOCK: u64 = i64::MAX as u64 - 1;

impl Item {
    pub fn new(mime: &str, data: impl Into<Vec<u8>>) -> Self {
        let data = data.into();
        Self {
            mime: mime.into(),
            hash: blake3::hash(&data).as_bytes().to_vec(),
            data,
        }
    }
}

impl Clip {
    pub fn text(text: impl Into<Vec<u8>>) -> Self {
        Self {
            items: vec![Item::new(TEXT, text)],
        }
    }

    pub fn get(&self, mime: &str) -> Option<&[u8]> {
        self.items
            .iter()
            .find(|item| item.mime == mime)
            .map(|item| item.data.as_slice())
    }

    pub fn plain(&self) -> Option<&str> {
        std::str::from_utf8(self.get(TEXT)?).ok()
    }

    pub fn fingerprint(&self) -> blake3::Hash {
        let mut h = blake3::Hasher::new();
        for item in &self.items {
            h.update(item.mime.as_bytes());
            h.update(&item.hash);
        }
        h.finalize()
    }

    pub fn validate(&self) -> Result<()> {
        ensure!(
            matches!(self.items.as_slice(), [_])
                || (self.items.len() == 2 && self.get(HTML).is_some() && self.get(TEXT).is_some()),
            "expected one item or HTML with a text fallback"
        );
        ensure!(self.encoded_len() <= MAX_FRAME - 128, "clipboard too large");
        for item in &self.items {
            let data = &item.data;
            ensure!(!data.is_empty(), "empty item");
            ensure!(
                blake3::hash(data).as_bytes().as_slice() == item.hash,
                "hash mismatch"
            );
            match item.mime.as_str() {
                TEXT | HTML => {
                    ensure!(
                        data.len() <= MAX_TEXT && !data.contains(&0),
                        "invalid text size or NUL"
                    );
                    std::str::from_utf8(data)?;
                }
                PNG => {
                    ensure!(data.len() <= MAX_IMAGE, "PNG too large");
                    // Decode one scanline at a time before acknowledging an image.
                    let decoder = png::Decoder::new_with_limits(
                        std::io::Cursor::new(data),
                        png::Limits {
                            bytes: 16 * 1024 * 1024,
                        },
                    );
                    let mut reader = decoder.read_info()?;
                    let info = reader.info();
                    ensure!(
                        info.width <= 8192
                            && info.height <= 8192
                            && u64::from(info.width) * u64::from(info.height) <= 16 * 1024 * 1024
                            && info.animation_control.is_none(),
                        "expected a still PNG up to 16 megapixels"
                    );
                    while reader.next_row()?.is_some() {}
                    reader.finish()?;
                }
                _ => anyhow::bail!("unsupported MIME type"),
            }
        }
        Ok(())
    }

    /// A conservative, local heuristic. Applications can mark additional content as sensitive.
    pub fn sensitive(&self) -> bool {
        self.items
            .iter()
            .filter(|item| item.mime != PNG)
            .any(|item| {
                let Ok(s) = std::str::from_utf8(&item.data) else {
                    return true;
                };
                let s = s.trim().to_ascii_lowercase();
                let digits = s.bytes().filter(u8::is_ascii_digit).count();
                (4..=8).contains(&digits)
                    && s.bytes()
                        .all(|b| b.is_ascii_digit() || b == b' ' || b == b'-')
                    || [
                        "password=",
                        "password:",
                        "password\":",
                        "passwd=",
                        "authorization: bearer",
                        "private key-----",
                        "验证码",
                        "one-time code",
                        "otp:",
                        "github_pat_",
                        "ghp_",
                        "sk-proj-",
                        "api_key=",
                        "access_token=",
                        "secret=",
                    ]
                    .iter()
                    .any(|k| s.contains(k))
            })
    }
}

impl FileOffer {
    pub fn validate(&self) -> Result<()> {
        // Keep only a single portable basename, including on Windows.
        let stem = self
            .name
            .split('.')
            .next()
            .unwrap_or_default()
            .trim()
            .to_ascii_uppercase();
        ensure!(
            !stem.is_empty()
                && self.name.len() <= 180
                && !self.name.ends_with([' ', '.'])
                && !self
                    .name
                    .contains(['/', '\\', ':', '<', '>', '"', '|', '?', '*'])
                && !self.name.chars().any(char::is_control)
                && !matches!(stem.as_str(), "CON" | "PRN" | "AUX" | "NUL")
                && !((stem.starts_with("COM") || stem.starts_with("LPT")) && stem.len() == 4),
            "unsafe file name"
        );
        ensure!(
            self.size <= MAX_FILE && self.hash.len() == 32,
            "invalid file metadata"
        );
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn roundtrip_and_tamper() {
        let mut clip = Clip::text("你好 🌏");
        clip.items.push(Item::new(HTML, "<b>你好 🌏</b>"));
        let mut decoded = Clip::decode(clip.encode_to_vec().as_slice()).unwrap();
        assert_eq!(decoded, clip);
        decoded.validate().unwrap();
        decoded.items[0].data[0] ^= 1;
        assert!(decoded.validate().is_err());
        assert!(Clip::text(vec![b'a'; MAX_TEXT + 1]).validate().is_err());
        assert!(Clip::text([0xff]).validate().is_err());
        assert!(
            Clip {
                items: vec![Item::new("text/uri-list", "file:///etc/hosts")]
            }
            .validate()
            .is_err()
        );
    }

    #[test]
    fn check_png_pixels_and_truncation() {
        let mut bytes = Vec::new();
        {
            let mut writer = png::Encoder::new(&mut bytes, 1, 1).write_header().unwrap();
            writer.write_image_data(&[42]).unwrap();
        }
        let clip = |bytes: &[u8]| Clip {
            items: vec![Item::new(PNG, bytes)],
        };
        clip(&bytes).validate().unwrap();
        assert!(clip(&bytes[..8]).validate().is_err());
        assert!(clip(&bytes[..bytes.len() - 16]).validate().is_err());
        let mut enormous = Vec::new();
        let _ = png::Encoder::new(&mut enormous, 8192, 8192)
            .write_header()
            .unwrap();
        assert!(clip(&enormous).validate().is_err());
    }

    #[test]
    fn filters_credentials_and_codes() {
        for secret in [
            " 012345 ",
            "123-456",
            "password=hidden",
            "验证码为 383020",
            "-----BEGIN OPENSSH PRIVATE KEY-----",
        ] {
            assert!(Clip::text(secret).sensitive());
        }
        assert!(!Clip::text("meeting 2026-03-13").sensitive());
    }

    #[test]
    fn reject_path_and_device_names() {
        for name in [
            "../bad", "a\\b", "/x", "a:foo", "NUL.txt", " .", "a\n", ".env", "COM2",
        ] {
            assert!(
                FileOffer {
                    name: name.into(),
                    size: 1,
                    hash: vec![1; 32]
                }
                .validate()
                .is_err()
            );
        }
    }
}

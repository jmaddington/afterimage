//! Pictures taken while the model is being left alone. Each is sealed by the host into one file, picture and text
//! together, and opened again only in memory when it is its turn for the secret check.
// AIDEV-NOTE: privacy-critical. Nothing here is written in the clear: the host seals it (AES-256-GCM, the key in the
// AIDEV-NOTE: Keychain). A file's name gives only when the picture was taken and a hash of the app it was of, so
// AIDEV-NOTE: forgetting a time, shutting an app out and expiry can find it without opening it.

use crate::detect::TextLine;
use crate::pages::Cover;
use crate::store::Moment;
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

pub const DIR: &str = "Waiting";
const EXT: &str = "aimg";
/// The most that may wait on disk. Past it the oldest go, as they would from a full queue.
pub const CAP_BYTES: u64 = 4 << 30;

/// All of a frame but its pixels.
#[derive(Serialize, Deserialize)]
// AIDEV-NOTE: `context` is the text of the other windows open at the time. It stays in this file, sealed, until the
// AIDEV-NOTE: picture is checked: shutting one of those apps out removes its own waiting pictures, not this text (afterimage-4lw follow-up).
pub struct Rest {
    pub lines: Vec<TextLine>,
    pub moment: Moment,
    pub display_key: String,
    pub covers: Vec<Cover>,
    pub context: Vec<TextLine>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Entry {
    pub path: PathBuf,
    pub taken_at: i64,
    pub app: u64,
    pub bytes: u64,
}

/// A bundle id as it shows in a file name. Whatever its case: exclusions match that way too.
pub fn app(bundle_id: &str) -> u64 {
    // FNV-1a: the same on every run, which the standard hasher doesn't promise.
    bundle_id.to_lowercase().bytes().fold(0xcbf2_9ce4_8422_2325, |h, b| (h ^ b as u64).wrapping_mul(0x0000_0100_0000_01b3))
}

pub fn path(root: &Path, taken_at: i64, bundle_id: &str) -> PathBuf {
    root.join(DIR).join(format!("{taken_at}-{:016x}-{:08x}.{EXT}", app(bundle_id), fastrand::u32(..)))
}

fn parse(p: &Path) -> Option<(i64, u64)> {
    if p.extension()? != EXT {
        return None;
    }
    let stem = p.file_stem()?.to_str()?;
    // The time may be negative; the other two parts never hold a dash.
    let mut parts = stem.rsplitn(3, '-');
    let (_, app, at) = (parts.next()?, parts.next()?, parts.next()?);
    Some((at.parse().ok()?, u64::from_str_radix(app, 16).ok()?))
}

/// What is waiting, oldest first.
pub fn list(root: &Path) -> Vec<Entry> {
    let mut v: Vec<Entry> = std::fs::read_dir(root.join(DIR))
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|e| {
            let path = e.path();
            let (taken_at, app) = parse(&path)?;
            Some(Entry { bytes: e.metadata().map_or(0, |m| m.len()), path, taken_at, app })
        })
        .collect();
    v.sort_by(|a, b| a.taken_at.cmp(&b.taken_at).then_with(|| a.path.cmp(&b.path)));
    v
}

pub fn count(root: &Path) -> u32 {
    std::fs::read_dir(root.join(DIR)).into_iter().flatten().flatten().filter(|e| parse(&e.path()).is_some()).count() as u32
}

/// Left half-written by a crash: never taken for a waiting picture, and not left lying either.
pub fn sweep(root: &Path) {
    for e in std::fs::read_dir(root.join(DIR)).into_iter().flatten().flatten() {
        if e.path().extension().is_some_and(|x| x == "part") {
            let _ = std::fs::remove_file(e.path());
        }
    }
}

/// Remove those `gone` picks out. Returns how many went.
pub fn remove(root: &Path, gone: impl Fn(&Entry) -> bool) -> u64 {
    let mut n = 0;
    for e in list(root).into_iter().filter(|e| gone(e)) {
        match std::fs::remove_file(&e.path) {
            Ok(()) => n += 1,
            Err(x) if x.kind() == std::io::ErrorKind::NotFound => {}
            Err(x) => log::error!("a waiting picture couldn't be removed: {x} [AIMG-WAITDEL]"),
        }
    }
    n
}

/// The oldest that must go for the rest to fit in `cap`.
pub fn over(entries: &[Entry], cap: u64) -> Vec<PathBuf> {
    let mut total: u64 = entries.iter().map(|e| e.bytes).sum();
    let mut out = Vec::new();
    for e in entries {
        if total <= cap {
            break;
        }
        total -= e.bytes;
        out.push(e.path.clone());
    }
    out
}

/// A small copy of a picture, each pixel the average of the ones it stands for. Returns (rgba, width, height), packed.
pub fn shrink(rgba: &[u8], width: u32, height: u32, stride: u32, max_edge: u32) -> (Vec<u8>, u32, u32) {
    let (w, h, st) = (width as usize, height as usize, stride as usize);
    let edge = w.max(h).max(1);
    let k = (max_edge.max(1) as f64 / edge as f64).min(1.0);
    let (ow, oh) = (((w as f64 * k).round() as usize).max(1), ((h as f64 * k).round() as usize).max(1));
    let mut out = vec![0u8; ow * oh * 4];
    for oy in 0..oh {
        let (y0, y1) = (oy * h / oh, ((oy + 1) * h / oh).max(oy * h / oh + 1).min(h));
        for ox in 0..ow {
            let (x0, x1) = (ox * w / ow, ((ox + 1) * w / ow).max(ox * w / ow + 1).min(w));
            let mut sum = [0u32; 4];
            for y in y0..y1 {
                for x in x0..x1 {
                    let p = y * st + x * 4;
                    for c in 0..4 {
                        sum[c] += rgba[p + c] as u32;
                    }
                }
            }
            let n = ((y1 - y0) * (x1 - x0)) as u32;
            let o = (oy * ow + ox) * 4;
            for c in 0..4 {
                out[o + c] = (sum[c] / n) as u8;
            }
        }
    }
    (out, ow as u32, oh as u32)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shrinking_averages_and_keeps_the_shape() {
        // 4x2, stride padded to 5 pixels: left half black, right half white.
        let mut px = vec![0u8; 5 * 4 * 2];
        for y in 0..2 {
            for x in 2..4 {
                px[y * 20 + x * 4..y * 20 + x * 4 + 4].copy_from_slice(&[255; 4]);
            }
            // Padding past the width is never read.
            px[y * 20 + 16..y * 20 + 20].copy_from_slice(&[9; 4]);
        }
        let (out, w, h) = shrink(&px, 4, 2, 20, 2);
        assert_eq!((w, h), (2, 1));
        assert_eq!(out, [0, 0, 0, 0, 255, 255, 255, 255]);
        // Already small: kept as it is, packed.
        let (same, w, h) = shrink(&px, 4, 2, 20, 100);
        assert_eq!((w, h, same.len()), (4, 2, 32));
        assert_eq!(&same[8..12], &[255; 4]);
    }

    #[test]
    fn a_file_name_says_when_and_a_hash_of_which_app_and_no_more() {
        let d = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(d.path().join(DIR)).unwrap();
        let (a, b, c) = (path(d.path(), 2000, "com.Example.App"), path(d.path(), -5, "com.other"), path(d.path(), 2000, "com.example.app"));
        for p in [&a, &b, &c] {
            std::fs::write(p, b"12345").unwrap();
        }
        std::fs::write(d.path().join(DIR).join("notes.txt"), b"x").unwrap();
        std::fs::write(d.path().join(DIR).join("junk.aimg"), b"x").unwrap();
        assert!(!a.to_string_lossy().to_lowercase().contains("example"));
        let l = list(d.path());
        assert_eq!(l.iter().map(|e| e.taken_at).collect::<Vec<_>>(), [-5, 2000, 2000]);
        assert_eq!((l[1].app, l[2].app, l[0].bytes), (app("COM.EXAMPLE.APP"), app("com.example.app"), 5));
        assert_ne!(l[0].app, l[1].app);
        assert_eq!(over(&l, 10), [l[0].path.clone()]);
        assert_eq!(over(&l, 15), Vec::<PathBuf>::new());
        let part = d.path().join(DIR).join("1-0-0.aimg.part");
        std::fs::write(&part, b"half").unwrap();
        sweep(d.path());
        assert!(!part.exists() && count(d.path()) == 3);
        assert_eq!(remove(d.path(), |e| e.app == app("com.example.app")), 2);
        assert_eq!(list(d.path()).len(), 1);
    }
}

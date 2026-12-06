//! The pictures a document shows: files of this computer, found from where the document is, read once and again
//! when they change.

use std::collections::HashMap;
use std::path::{Component, Path, PathBuf};
use std::sync::Arc;
use std::time::SystemTime;

use super::model::Pictures;
use crate::geom::Size;
use crate::paint::{Backend, ImageSource};

/// Larger files are not read: a picture that size is not one for a page of text.
const LIMIT: u64 = 48 * 1024 * 1024;

struct Entry {
    modified: Option<SystemTime>,
    length: u64,
    picture: Option<(ImageSource, Size)>,
}

#[derive(Default)]
pub struct PictureStore {
    /// The folder of the document, and of the repository (a path that starts with `/` counts from there).
    base: Option<PathBuf>,
    root: Option<PathBuf>,
    entries: HashMap<PathBuf, Entry>,
}

/// Whether a reference leads to the network (or holds the picture itself), and not to a file.
pub fn is_remote(reference: &str) -> bool {
    let lower = reference.trim_start().to_ascii_lowercase();
    lower.starts_with("http://") || lower.starts_with("https://") || lower.starts_with("//") || lower.starts_with("data:")
}

/// `%41` as `A`, and so on; what is not a valid escape stays as written.
pub fn percent_decoded(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        let hex = |b: u8| (b as char).to_digit(16);
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            if let (Some(high), Some(low)) = (hex(bytes[i + 1]), hex(bytes[i + 2])) {
                out.push((high * 16 + low) as u8);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8(out).unwrap_or_else(|_| text.to_string())
}

/// A path without `.` and `..` parts, as far as that can be told without asking the disk.
pub fn standardized(path: &Path) -> PathBuf {
    let mut out = PathBuf::new();
    for part in path.components() {
        match part {
            Component::CurDir => {}
            Component::ParentDir => {
                if !out.pop() {
                    out.push("..");
                }
            }
            other => out.push(other.as_os_str()),
        }
    }
    out
}

impl PictureStore {
    /// Where references are counted from. Pictures read from somewhere else are let go.
    pub fn set_place(&mut self, base: Option<PathBuf>, root: Option<PathBuf>) {
        if self.base != base || self.root != root {
            self.base = base;
            self.root = root;
            self.entries.clear();
        }
    }

    /// The file a reference names, if it is a file on this computer that exists.
    pub fn resolve(&self, reference: &str) -> Option<PathBuf> {
        let trimmed = reference.trim();
        if trimmed.is_empty() || is_remote(trimmed) {
            return None;
        }
        let cut = trimmed.find(['#', '?']).unwrap_or(trimmed.len());
        let path = percent_decoded(&trimmed[..cut]);
        let file = if let Some(rest) = path.strip_prefix("file://") {
            PathBuf::from(rest)
        } else if let Some(rest) = path.strip_prefix('/') {
            self.root.as_ref()?.join(rest)
        } else {
            self.base.as_ref()?.join(&path)
        };
        let file = standardized(&file);
        file.is_file().then_some(file)
    }

    /// Whether a picture that was read has changed on disk since (or is gone).
    pub fn any_changed(&self) -> bool {
        self.entries.iter().any(|(path, entry)| {
            let meta = std::fs::metadata(path).ok();
            meta.as_ref().and_then(|m| m.modified().ok()) != entry.modified || meta.map_or(0, |m| m.len()) != entry.length
        })
    }

    /// The picture in a file and its size, read again when the file has changed.
    pub fn picture(&mut self, path: &Path, backend: &dyn Backend) -> Option<(ImageSource, Size)> {
        let meta = std::fs::metadata(path).ok()?;
        let (modified, length) = (meta.modified().ok(), meta.len());
        if let Some(entry) = self.entries.get(path) {
            if entry.modified == modified && entry.length == length {
                return entry.picture.clone();
            }
        }
        let picture = (length <= LIMIT)
            .then(|| std::fs::read(path).ok())
            .flatten()
            .map(|bytes| ImageSource::new(Arc::new(bytes)))
            .and_then(|source| backend.image_size(&source).filter(|s| s.w >= 1.0 && s.h >= 1.0).map(|size| (source, size)));
        self.entries.insert(path.to_path_buf(), Entry { modified, length, picture: picture.clone() });
        picture
    }
}

/// The store, with what it takes to read a picture's size.
pub struct PictureLoader<'a> {
    pub store: &'a mut PictureStore,
    pub backend: &'a dyn Backend,
}

impl Pictures for PictureLoader<'_> {
    fn resolve(&mut self, reference: &str) -> Option<PathBuf> {
        self.store.resolve(reference)
    }

    fn size(&mut self, path: &Path) -> Option<Size> {
        self.store.picture(path, self.backend).map(|(_, size)| size)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn references_are_decoded_and_found_from_the_document() {
        assert_eq!(percent_decoded("a%20b%2Fc"), "a b/c");
        assert_eq!(percent_decoded("100%"), "100%");
        assert_eq!(percent_decoded("%zz%4"), "%zz%4");
        assert_eq!(percent_decoded("%E4%B8%AD"), "中");
        assert_eq!(standardized(Path::new("/a/b/../c/./d")), PathBuf::from("/a/c/d"));
        assert!(is_remote("https://example.com/a.png") && is_remote("//example.com/a.png") && is_remote("data:image/png;base64,AAAA"));
        assert!(!is_remote("docs/a.png"));

        let folder = std::env::temp_dir().join(format!("diffcode-md-pictures-{}", std::process::id()));
        let docs = folder.join("docs");
        std::fs::create_dir_all(&docs).unwrap();
        std::fs::write(folder.join("logo one.png"), b"x").unwrap();
        let mut store = PictureStore::default();
        assert_eq!(store.resolve("../logo%20one.png"), None, "nowhere to count from yet");
        store.set_place(Some(docs.clone()), Some(folder.clone()));
        assert_eq!(store.resolve("../logo%20one.png?raw=true"), Some(folder.join("logo one.png")));
        assert_eq!(store.resolve("/logo one.png#top"), Some(folder.join("logo one.png")));
        assert_eq!(store.resolve("missing.png"), None);
        assert_eq!(store.resolve("https://example.com/logo.png"), None);
        assert_eq!(store.resolve(".."), None, "a folder is not a picture");
        std::fs::remove_dir_all(&folder).unwrap();
    }
}

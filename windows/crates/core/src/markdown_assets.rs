//! Where pictures pasted into or dropped on a Markdown page go (#42): a picture of the repository is linked where
//! it is; any other is put in `assets/` beside the Markdown file, under a name no file there has yet, and linked
//! there.
//!
//! The Mac version is `Sources/Dif/Core/MarkdownAssets.swift`.

use std::path::{Component, Path, PathBuf};

use crate::util::LocalTime;

const PICTURE_EXTENSIONS: [&str; 12] = ["png", "jpg", "jpeg", "gif", "webp", "svg", "bmp", "tif", "tiff", "heic", "avif", "ico"];

pub fn is_picture(file: &Path) -> bool {
    file.extension().and_then(|e| e.to_str()).is_some_and(|e| PICTURE_EXTENSIONS.contains(&e.to_ascii_lowercase().as_str()))
}

/// The name a pasted picture gets, from when it was pasted (seconds since 1970): `image-20261206-153012.png`.
pub fn pasted_name(secs: i64) -> String {
    pasted_name_at(crate::util::local_time(secs), secs.rem_euclid(60) as u32)
}

fn pasted_name_at(t: LocalTime, second: u32) -> String {
    format!("image-{:04}{:02}{:02}-{:02}{:02}{:02}.png", t.year, t.month, t.day, t.hour, t.minute, second)
}

/// `name` in `folder`, or `name-2`, `name-3`… when that is taken.
pub fn free_file(folder: &Path, name: &str) -> PathBuf {
    let (stem, extension) = match name.rsplit_once('.') {
        Some((stem, extension)) if !stem.is_empty() => (stem, Some(extension)),
        _ => (name, None),
    };
    let mut file = folder.join(name);
    let mut n = 1;
    while file.exists() {
        n += 1;
        file = folder.join(match extension {
            Some(extension) => format!("{stem}-{n}.{extension}"),
            None => format!("{stem}-{n}"),
        });
    }
    file
}

/// A path's parts without `.` and `..`, as far as that can be told without asking the disk.
fn parts(path: &Path) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for part in path.components() {
        match part {
            Component::Prefix(prefix) => out.push(prefix.as_os_str().to_string_lossy().into_owned()),
            Component::RootDir => out.push("/".into()),
            Component::CurDir => {}
            Component::ParentDir => {
                if out.last().is_some_and(|last| last != "/" && last != "..") {
                    out.pop();
                } else {
                    out.push("..".into());
                }
            }
            Component::Normal(name) => out.push(name.to_string_lossy().into_owned()),
        }
    }
    out
}

/// How a document in `folder` links to `file`: a path from the folder, with `/` between its parts and with what
/// Markdown would read otherwise escaped.
pub fn reference(file: &Path, folder: &Path) -> String {
    let (to, from) = (parts(file), parts(folder));
    let mut common = 0;
    while common + 1 < to.len() && common < from.len() && to[common] == from[common] {
        common += 1;
    }
    let ups = std::iter::repeat_n("..".to_string(), from.len() - common);
    ups.chain(to[common..].iter().map(|part| escaped(part))).collect::<Vec<_>>().join("/")
}

/// The Markdown that shows a picture, named by its file.
pub fn markdown(reference: &str, file: &Path) -> String {
    let stem = file.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
    let mut name = String::with_capacity(stem.len());
    for c in stem.chars() {
        if matches!(c, '\\' | '[' | ']') {
            name.push('\\');
        }
        name.push(c);
    }
    format!("![{name}]({reference})")
}

/// Puts pictures where the document in `folder` (of the repository at `root`) links them, and gives the Markdown
/// for them: files of the repository stay where they are, others are copied into `assets/`, and `png` (a pasted
/// picture) is written there. None when nothing could be put anywhere.
pub fn place(files: &[PathBuf], png: Option<&[u8]>, folder: &Path, root: Option<&Path>, now: i64) -> Option<String> {
    let assets = folder.join("assets");
    let ensure_assets = || std::fs::create_dir_all(&assets).is_ok();
    let mut shown = Vec::new();
    for file in files.iter().filter(|file| is_picture(file)) {
        let inside = root.is_some_and(|root| {
            let (file, root) = (parts(file), parts(root));
            file.len() > root.len() && file.starts_with(&root)
        });
        if inside {
            shown.push(markdown(&reference(file, folder), file));
        } else if ensure_assets() {
            let Some(name) = file.file_name().map(|n| n.to_string_lossy().into_owned()) else { continue };
            let copy = free_file(&assets, &name);
            if std::fs::copy(file, &copy).is_ok() {
                shown.push(markdown(&reference(&copy, folder), &copy));
            }
        }
    }
    if let Some(png) = png {
        if ensure_assets() {
            let file = free_file(&assets, &pasted_name(now));
            if std::fs::write(&file, png).is_ok() {
                shown.push(markdown(&reference(&file, folder), &file));
            }
        }
    }
    (!shown.is_empty()).then(|| shown.join("\n\n"))
}

fn escaped(part: &str) -> String {
    let mut out = String::with_capacity(part.len());
    for c in part.chars() {
        match c {
            '%' => out.push_str("%25"),
            ' ' => out.push_str("%20"),
            '(' => out.push_str("%28"),
            ')' => out.push_str("%29"),
            '<' => out.push_str("%3C"),
            '>' => out.push_str("%3E"),
            _ => out.push(c),
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The same as the Mac test `testNamesAndReferences`.
    #[test]
    fn names_and_references() {
        let t = LocalTime { year: 2026, month: 12, day: 6, hour: 9, minute: 5 };
        assert_eq!(pasted_name_at(t, 7), "image-20261206-090507.png");
        let docs = Path::new("/r/docs");
        assert_eq!(reference(Path::new("/r/docs/assets/a b.png"), docs), "assets/a%20b.png");
        assert_eq!(reference(Path::new("/r/img/x(1)<2>%.png"), docs), "../img/x%281%29%3C2%3E%25.png");
        assert_eq!(reference(Path::new("/r/docs/图.png"), docs), "图.png");
        assert_eq!(markdown("assets/a.png", Path::new("/r/a [1].png")), "![a \\[1\\]](assets/a.png)");
        assert!(is_picture(Path::new("/a/B.JPG")));
        assert!(!is_picture(Path::new("/a/notes.txt")));
    }

    /// The same as the Mac test `testPicturesArePlacedBesideTheDocument`, the pasted picture's name aside.
    #[test]
    fn pictures_are_placed_beside_the_document() {
        let root = std::env::temp_dir().join(format!("diffcode-assets-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&root);
        let docs = root.join("docs");
        std::fs::create_dir_all(docs.join("assets")).unwrap();
        std::fs::create_dir_all(root.join("img")).unwrap();
        let inside = root.join("img/logo.png");
        std::fs::write(&inside, b"logo").unwrap();
        let outside = std::env::temp_dir().join(format!("diffcode-outside-{}.png", std::process::id()));
        std::fs::write(&outside, b"outside").unwrap();
        let now = 1_765_000_000;
        std::fs::write(docs.join("assets").join(pasted_name(now)), b"taken").unwrap();

        let files = [inside, outside.clone(), root.join("notes.txt")];
        let markdown = place(&files, Some(b"png"), &docs, Some(&root), now).unwrap();
        let name = outside.file_name().unwrap().to_string_lossy().into_owned();
        let stem = outside.file_stem().unwrap().to_string_lossy().into_owned();
        let pasted = pasted_name(now).replace(".png", "-2");
        assert_eq!(markdown, format!("![logo](../img/logo.png)\n\n![{stem}](assets/{name})\n\n![{pasted}](assets/{pasted}.png)"));
        assert_eq!(std::fs::read(docs.join("assets").join(&name)).unwrap(), b"outside");
        assert_eq!(std::fs::read(docs.join("assets").join(format!("{pasted}.png"))).unwrap(), b"png");
        assert_eq!(place(&[], None, &docs, Some(&root), now), None);
        let _ = std::fs::remove_dir_all(&root);
        std::fs::remove_file(&outside).unwrap();
    }
}

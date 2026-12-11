//! Authors' pictures for the Log and the Git graph (#82). GitHub shows the picture of the account a commit email
//! belongs to without signing in (`avatars.githubusercontent.com/u/e?email=`, the address GitHub Desktop uses), so a
//! repository on github.com gets them; the emails of a repository anywhere else stay on this computer. A picture is
//! kept on disk for a week, and so is the fact that GitHub does not know an email (it answers with its default
//! picture then), so each email is asked for once a week at most.

use std::collections::{HashMap, HashSet, VecDeque};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, SystemTime};

use crate::core::util::sha256_hex;
use crate::paint::ImageSource;
use crate::platform::{HttpBytes, Waker};

/// The size asked for, in pixels: enough for the largest place a picture shows, on a screen at 200%.
pub const PIXELS: u32 = 64;
/// GitHub's picture for an email it does not know: its SHA-256, which GitHub also sends as the ETag.
pub const DEFAULT_DIGEST: &str = "6fc333308ecddc5d9d3c67b9df7f74161551c2cfa5f7229eb1286693ed377401";
const KEEP_FOR: Duration = Duration::from_secs(7 * 24 * 3600);
/// How many are asked for at once, so a Log of many authors does not open dozens of connections.
const AT_ONCE: usize = 4;
/// Larger answers are not pictures of a person.
const LIMIT: usize = 1 << 20;

#[derive(Default)]
struct State {
    pictures: HashMap<String, ImageSource>,
    asked: HashSet<String>,
    waiting: VecDeque<String>,
    running: usize,
}

fn state() -> &'static Mutex<State> {
    static STATE: OnceLock<Mutex<State>> = OnceLock::new();
    STATE.get_or_init(Default::default)
}

/// How many pictures have arrived, for whoever wants to know that something changed.
static ARRIVALS: AtomicU64 = AtomicU64::new(0);

pub fn arrivals() -> u64 {
    ARRIVALS.load(Ordering::SeqCst)
}

/// An email as the pictures are kept by.
pub fn key(email: &str) -> String {
    email.trim().to_lowercase()
}

/// Where GitHub has `key`'s picture.
pub fn url(key: &str) -> String {
    let mut email = String::new();
    for b in key.bytes() {
        if b.is_ascii_alphanumeric() || b"-._~@".contains(&b) {
            email.push(b as char);
        } else {
            email.push_str(&format!("%{b:02X}"));
        }
    }
    format!("https://avatars.githubusercontent.com/u/e?email={email}&s={PIXELS}")
}

/// `email`'s picture once it has arrived. Until then asks for it (once a run) through `fetch`, and `wake` is called
/// when it comes.
pub fn picture(email: &str, fetch: &HttpBytes, wake: &Waker) -> Option<ImageSource> {
    let key = key(email);
    let mut state = state().lock().ok()?;
    if let Some(picture) = state.pictures.get(&key) {
        return Some(picture.clone());
    }
    if !key.contains('@') || !state.asked.insert(key.clone()) {
        return None;
    }
    state.waiting.push_back(key);
    if state.running < AT_ONCE {
        state.running += 1;
        let (fetch, wake) = (fetch.clone(), wake.clone());
        std::thread::spawn(move || work(fetch, wake));
    }
    None
}

/// Reads what is waiting, one at a time, until nothing is.
fn work(fetch: HttpBytes, wake: Waker) {
    loop {
        let key = {
            let Ok(mut state) = state().lock() else { return };
            match state.waiting.pop_front() {
                Some(key) => key,
                None => {
                    state.running -= 1;
                    return;
                }
            }
        };
        if let Some(bytes) = load(&key, &fetch) {
            if let Ok(mut state) = state().lock() {
                state.pictures.insert(key, ImageSource::new(Arc::new(bytes)));
            }
            ARRIVALS.fetch_add(1, Ordering::SeqCst);
            wake();
        }
    }
}

/// The picture for `key`: from disk while it is fresh, else from GitHub. None when GitHub does not know the email,
/// or cannot be reached (then not written down, so the next run asks again).
fn load(key: &str, fetch: &HttpBytes) -> Option<Vec<u8>> {
    let folder = folder();
    let name = sha256_hex(key.as_bytes());
    let file = folder.join(&name);
    let unknown = folder.join(format!("{name}.none"));
    if is_fresh(&file) {
        if let Ok(bytes) = std::fs::read(&file) {
            if !bytes.is_empty() {
                return Some(bytes);
            }
        }
    }
    if is_fresh(&unknown) {
        return None;
    }
    let bytes = fetch(&url(key)).ok().filter(|b| !b.is_empty() && b.len() < LIMIT)?;
    let _ = std::fs::create_dir_all(&folder);
    if sha256_hex(&bytes) == DEFAULT_DIGEST {
        let _ = std::fs::write(&unknown, []);
        let _ = std::fs::remove_file(&file);
        return None;
    }
    let _ = std::fs::write(&file, &bytes);
    let _ = std::fs::remove_file(&unknown);
    Some(bytes)
}

fn is_fresh(path: &std::path::Path) -> bool {
    let modified = std::fs::metadata(path).and_then(|m| m.modified()).ok();
    modified.and_then(|m| SystemTime::now().duration_since(m).ok()).is_some_and(|age| age < KEEP_FOR)
}

/// The cache folder: Local AppData on Windows, the XDG cache elsewhere; this run's scratch folder failing those.
fn folder() -> PathBuf {
    let env = |name: &str| std::env::var_os(name).filter(|v| !v.is_empty()).map(PathBuf::from);
    let base = if cfg!(windows) {
        env("LOCALAPPDATA").map(|p| p.join("DiffCode"))
    } else {
        env("XDG_CACHE_HOME").or_else(|| env("HOME").map(|h| h.join(".cache"))).map(|p| p.join("DiffCode"))
    };
    base.unwrap_or_else(|| crate::core::diff::scratch_directory().to_path_buf()).join("avatars")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_pictures_address_escapes_what_an_email_may_hold() {
        assert_eq!(
            url("41898282+github-actions[bot]@users.noreply.github.com"),
            "https://avatars.githubusercontent.com/u/e?email=41898282%2Bgithub-actions%5Bbot%5D@users.noreply.github.com&s=64"
        );
        assert_eq!(key("  Mia@Example.COM \n"), "mia@example.com");
        assert_eq!(sha256_hex(b""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855");
    }

    #[test]
    fn the_branch_line_names_a_few_and_counts_the_rest() {
        use crate::views::components::branches_text;
        let names = |n: usize| (1..=n).map(|i| format!("b{i}")).collect::<Vec<_>>();
        assert_eq!(branches_text(&[]), "On no branch");
        assert_eq!(branches_text(&names(2)), "b1, b2");
        assert_eq!(branches_text(&names(6)), "b1, b2, b3, b4, b5, b6");
        assert_eq!(branches_text(&names(9)), "b1, b2, b3, b4, b5, b6 and 3 more");
    }
}

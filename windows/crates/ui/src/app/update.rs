//! Looking for a newer DiffCode on Windows and Linux, where nothing updates it: the latest release is checked at launch
//! and once a day while DiffCode stays open, and offered in the sidebar, a toast and a dialog whose Download fetches
//! the package. (The Mac app updates itself with Sparkle.)
//!
//! The release is read from our own copy of it first (`MIRROR`, written by `release/publish_downloads_r2.sh`), whose
//! packages download from the same place: GitHub cannot be reached everywhere — where the connection to it fails, the
//! check said "the secure connection failed". GitHub's API answers when the copy cannot be read; Download then opens
//! the release page. Either way only a release that already carries the build for this system counts, so nobody is
//! sent to a page without it while the release is still being built.

use std::time::{Duration, Instant};

use super::dialog::{DialogRequest, DialogStyle};
use super::{App, PlatformRequest};
use crate::core::lang::l;
use crate::core::lf;
use crate::icons::Icon;
use crate::platform::HttpGet;

pub const LATEST: &str = "https://api.github.com/repos/ihou/DiffCode/releases/latest";
/// Our copy of the latest release: its version, page, packages and what is new.
pub const MIRROR: &str = "https://r2-public.nanshanbei.com/diffcode/releases/latest.json";
const RELEASE_PAGE: &str = "https://github.com/ihou/DiffCode/releases/tag/";
/// What a release must carry to be offered here: the Windows installer, or the Linux package for this processor.
fn package() -> String {
    if cfg!(target_os = "linux") {
        format!("DiffCode-linux-{}.tar.gz", std::env::consts::ARCH)
    } else {
        "DiffCode-Setup-x64.exe".into()
    }
}
const DAY: Duration = Duration::from_secs(24 * 60 * 60);

/// The version running.
pub const CURRENT: &str = env!("CARGO_PKG_VERSION");

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Release {
    /// Without the tag's leading "v".
    pub version: String,
    pub page: String,
    /// The package for this system, from our copy; None: Download opens `page`.
    pub download: Option<String>,
    /// What is new, a few words for each change, in the interface's language.
    pub notes: Vec<String>,
}

#[derive(Default)]
pub struct Updates {
    http: Option<HttpGet>,
    /// A release newer than this one, from the last check.
    pub available: Option<Release>,
    pub checking: bool,
    /// How the last check ended: Ok, or why it could not be done.
    pub last: Option<Result<(), String>>,
    /// The check under way was asked for (Settings, Find Action), so it answers even when there is nothing new.
    manual: bool,
    next: Option<Instant>,
}

/// The latest release from GitHub's JSON for it: None when it does not carry the build for this system yet.
pub fn parse_release(json: &str) -> Result<Option<Release>, String> {
    parse_release_for(json, &package())
}

fn parse_release_for(json: &str, package: &str) -> Result<Option<Release>, String> {
    let tag = string_field(json, "tag_name").ok_or_else(|| l("GitHub sent an unexpected reply", "GitHub 返回了意外的内容"))?;
    if !json.contains(&format!("\"{package}\"")) {
        return Ok(None);
    }
    Ok(Some(Release { version: tag.trim_start_matches('v').to_string(), page: format!("{RELEASE_PAGE}{tag}"), download: None, notes: Vec::new() }))
}

/// The latest release from our copy's `latest.json`: None when it does not carry the build for this system yet.
pub fn parse_mirror(json: &str) -> Result<Option<Release>, String> {
    parse_mirror_for(json, &package(), crate::core::lang::is_chinese())
}

fn parse_mirror_for(json: &str, package: &str, chinese: bool) -> Result<Option<Release>, String> {
    let version = string_field(json, "version").ok_or_else(|| l("the update server sent an unexpected reply", "更新服务器返回了意外的内容"))?;
    let Some(download) = string_field(json, package) else { return Ok(None) };
    let page = string_field(json, "page").unwrap_or_else(|| format!("{RELEASE_PAGE}v{version}"));
    let notes = string_list(json, if chinese { "notes_zh" } else { "notes_en" });
    Ok(Some(Release { version, page, download: Some(download), notes }))
}

/// Where the latest release is read: our copy, and GitHub when the copy cannot be read. The copy's error is the one
/// told when neither answers.
fn latest_release(http: &HttpGet) -> Result<Option<Release>, String> {
    match http(MIRROR).and_then(|json| parse_mirror(&json)) {
        Ok(release) => Ok(release),
        Err(e) => http(LATEST).and_then(|json| parse_release(&json)).map_err(|_| e),
    }
}

/// The strings of the first `"name": ["…", "…"]` in `json` (no escapes are expected).
fn string_list(json: &str, name: &str) -> Vec<String> {
    let Some(at) = json.find(&format!("\"{name}\"")) else { return Vec::new() };
    let rest = json[at + name.len() + 2..].trim_start();
    let Some(rest) = rest.strip_prefix(':').map(str::trim_start).and_then(|r| r.strip_prefix('[')) else { return Vec::new() };
    let Some(end) = rest.find(']') else { return Vec::new() };
    rest[..end].split('"').skip(1).step_by(2).map(str::to_string).filter(|s| !s.is_empty()).collect()
}

/// The value of the first `"name": "value"` in `json` (no escapes are expected in the fields read).
fn string_field(json: &str, name: &str) -> Option<String> {
    let rest = &json[json.find(&format!("\"{name}\""))? + name.len() + 2..];
    let rest = rest.trim_start().strip_prefix(':')?.trim_start().strip_prefix('"')?;
    Some(rest[..rest.find('"')?].to_string())
}

/// Whether version `a` comes after `b`, comparing the numbers of "major.minor.patch" (a suffix such as "-beta" is
/// ignored).
pub fn is_newer(a: &str, b: &str) -> bool {
    let numbers = |v: &str| -> Vec<u64> {
        let core = v.split(['-', '+']).next().unwrap_or("");
        core.split('.').map(|p| p.chars().take_while(char::is_ascii_digit).collect::<String>().parse().unwrap_or(0)).collect()
    };
    let (mut x, mut y) = (numbers(a), numbers(b));
    let n = x.len().max(y.len());
    x.resize(n, 0);
    y.resize(n, 0);
    x > y
}

impl App {
    /// Where the platform can fetch from the web: Windows, and Linux with curl or wget. The harness never checks.
    pub fn updates_supported(&self) -> bool {
        self.update.http.is_some()
    }

    pub(super) fn start_updates(&mut self, http: Option<HttpGet>) {
        self.update.http = http;
        if self.settings.check_updates {
            self.check_for_updates(false);
        }
    }

    /// The daily check while DiffCode stays open; run every frame, cheap until it is due.
    pub(super) fn tick_updates(&mut self) {
        if self.settings.check_updates && self.update.next.is_some_and(|t| Instant::now() >= t) {
            self.check_for_updates(false);
        }
    }

    /// Looks for a newer release. `manual`: asked for, so the answer shows whatever it is.
    pub fn check_for_updates(&mut self, manual: bool) {
        let Some(http) = self.update.http.clone() else {
            if manual {
                self.show_toast(l("This copy of DiffCode does not check for updates", "这个 DiffCode 不检查更新"));
            }
            return;
        };
        self.update.manual |= manual;
        if self.update.checking {
            return;
        }
        self.update.checking = true;
        self.update.next = None;
        self.jobs.spawn(move || latest_release(&http), |app, result| app.finished_update_check(result));
    }

    fn finished_update_check(&mut self, result: Result<Option<Release>, String>) {
        self.update.checking = false;
        self.update.next = Some(Instant::now() + DAY);
        let manual = std::mem::take(&mut self.update.manual);
        match result {
            Ok(Some(release)) if is_newer(&release.version, CURRENT) => {
                let news = self.update.available.as_ref() != Some(&release);
                let skipped = self.settings.skipped_update.as_deref() == Some(release.version.as_str());
                self.update.available = Some(release.clone());
                self.update.last = Some(Ok(()));
                if manual {
                    self.show_update_dialog();
                } else if news && !skipped {
                    let v = release.version;
                    self.show_toast_action(lf!("DiffCode {v} is available", "DiffCode {v} 已发布"), l("Details", "查看"), |app| app.show_update_dialog());
                }
            }
            Ok(_) => {
                self.update.available = None;
                self.update.last = Some(Ok(()));
                if manual {
                    self.show_toast(lf!("DiffCode {CURRENT} is up to date", "DiffCode {CURRENT} 已是最新版本"));
                }
            }
            Err(e) => {
                if manual {
                    self.show_toast(lf!("Couldn't check for updates: {e}", "检查更新失败：{e}"));
                }
                self.update.last = Some(Err(e));
            }
        }
    }

    /// The newer release, unless it is the one the user chose to skip.
    pub fn update_offered(&self) -> Option<&Release> {
        self.update.available.as_ref().filter(|r| self.settings.skipped_update.as_deref() != Some(r.version.as_str()))
    }

    /// Download (the package, or the release page), Later, or Skip This Version.
    pub fn show_update_dialog(&mut self) {
        let Some(release) = self.update.available.clone() else { return };
        let v = release.version.clone();
        let mut message = String::new();
        if !release.notes.is_empty() {
            let news = release.notes.join(&l("; ", "；"));
            message = lf!("What's new: {news}.\n\n", "新版本：{news}。\n\n");
        }
        message += &match (release.download.is_some(), cfg!(target_os = "linux")) {
            (true, true) => lf!(
                "You have {CURRENT}. Download saves the Linux package; run install.sh from it to update. Your projects and settings are kept.",
                "当前版本是 {CURRENT}。点「下载」保存 Linux 安装包，运行其中的 install.sh 即可更新，项目和设置会保留。"
            ),
            (true, false) => lf!(
                "You have {CURRENT}. Download saves the installer; installing it keeps your projects and settings.",
                "当前版本是 {CURRENT}。点「下载」保存安装包，安装新版本会保留你的项目和设置。"
            ),
            (false, true) => lf!(
                "You have {CURRENT}. The download page has the Linux package and what is new; run install.sh from the new download to update. Your projects and settings are kept.",
                "当前版本是 {CURRENT}。下载页上有 Linux 安装包和更新说明；运行新下载包里的 install.sh 即可更新，项目和设置会保留。"
            ),
            (false, false) => lf!(
                "You have {CURRENT}. The download page has the installer and what is new; installing it keeps your projects and settings.",
                "当前版本是 {CURRENT}。下载页上有安装包和更新说明；安装新版本会保留你的项目和设置。"
            ),
        };
        let target = release.download.clone().unwrap_or(release.page.clone());
        let mut request = DialogRequest::new(DialogStyle::Info, Icon::ArrowDownload, lf!("DiffCode {v} is available", "DiffCode {v} 已发布"), l("Download", "下载"))
            .message(message)
            .confirm(move |app| app.requests.push(PlatformRequest::OpenUrl(target)));
        request.cancel_title = Some(l("Later", "稍后"));
        request.alternate_title = Some(l("Skip This Version", "跳过此版本"));
        request.on_alternate = Some(Box::new(move |app: &mut App| {
            app.settings.skipped_update = Some(v);
            app.settings.save();
        }));
        self.ask(request);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn compares_versions() {
        assert!(is_newer("0.3.1", "0.3.0"));
        assert!(is_newer("0.10.0", "0.9.9"));
        assert!(is_newer("1.0", "0.99.99"));
        assert!(!is_newer("0.3.0", "0.3.0"));
        assert!(!is_newer("0.3.0", "0.3.1"));
        assert!(!is_newer("0.3.1-beta", "0.3.1"));
    }

    #[test]
    fn reads_the_release() {
        let json = r#"{"url":"x","html_url":"https://github.com/ihou/DiffCode/releases/tag/v0.3.1","tag_name" : "v0.3.1",
            "author":{"html_url":"https://github.com/someone"},
            "assets":[{"name":"DiffCode.pkg"},{"name": "DiffCode-Setup-x64.exe","browser_download_url":"u"}]}"#;
        let r = parse_release_for(json, "DiffCode-Setup-x64.exe").unwrap().unwrap();
        assert_eq!(r.version, "0.3.1");
        assert_eq!(r.page, "https://github.com/ihou/DiffCode/releases/tag/v0.3.1");
        // Published, but the Windows build is not attached yet.
        assert_eq!(parse_release_for(r#"{"tag_name":"v0.3.2","assets":[{"name":"DiffCode.pkg"}]}"#, "DiffCode-Setup-x64.exe"), Ok(None));
        assert!(parse_release(r#"{"message":"API rate limit exceeded"}"#).is_err());
    }

    #[test]
    fn linux_waits_for_its_own_package() {
        // The Windows installer is up, the Linux packages are still being built.
        let windows_only = r#"{"tag_name":"v0.5.0","assets":[{"name":"DiffCode-Setup-x64.exe"}]}"#;
        assert_eq!(parse_release_for(windows_only, "DiffCode-linux-x86_64.tar.gz"), Ok(None));
        let both = r#"{"tag_name":"v0.5.0","assets":[{"name":"DiffCode-Setup-x64.exe"},{"name":"DiffCode-linux-x86_64.tar.gz"}]}"#;
        assert_eq!(parse_release_for(both, "DiffCode-linux-x86_64.tar.gz").unwrap().map(|r| r.version), Some("0.5.0".into()));
        // An Arm machine wants the Arm package.
        assert_eq!(parse_release_for(both, "DiffCode-linux-aarch64.tar.gz"), Ok(None));
        assert!(package().starts_with("DiffCode-"));
    }

    /// What `release/publish_downloads_r2.sh` writes.
    const MIRRORED: &str = r#"{
  "version": "0.18.0",
  "page": "https://github.com/ihou/DiffCode/releases/tag/v0.18.0",
  "files": {
    "DiffCode-Setup-x64.exe": "https://r2-public.nanshanbei.com/diffcode/releases/0.18.0/DiffCode-Setup-x64.exe",
    "DiffCode-linux-x86_64.tar.gz": "https://r2-public.nanshanbei.com/diffcode/releases/0.18.0/DiffCode-linux-x86_64.tar.gz"
  },
  "notes_en": ["Prominent scroll bars", "Update checks without GitHub"],
  "notes_zh": ["醒目的滚动条", "检查更新不再依赖 GitHub"]
}"#;

    #[test]
    fn reads_our_copy_of_the_release() {
        let r = parse_mirror_for(MIRRORED, "DiffCode-Setup-x64.exe", false).unwrap().unwrap();
        assert_eq!(r.version, "0.18.0");
        assert_eq!(r.page, "https://github.com/ihou/DiffCode/releases/tag/v0.18.0");
        assert_eq!(r.download.as_deref(), Some("https://r2-public.nanshanbei.com/diffcode/releases/0.18.0/DiffCode-Setup-x64.exe"));
        assert_eq!(r.notes, vec!["Prominent scroll bars", "Update checks without GitHub"]);
        let zh = parse_mirror_for(MIRRORED, "DiffCode-linux-x86_64.tar.gz", true).unwrap().unwrap();
        assert_eq!(zh.download.as_deref(), Some("https://r2-public.nanshanbei.com/diffcode/releases/0.18.0/DiffCode-linux-x86_64.tar.gz"));
        assert_eq!(zh.notes, vec!["醒目的滚动条", "检查更新不再依赖 GitHub"]);
        // Not carrying this system's package (yet): nothing to offer.
        assert_eq!(parse_mirror_for(MIRRORED, "DiffCode-linux-aarch64.tar.gz", false), Ok(None));
        // Something else answered (a captive portal's page, an error).
        assert!(parse_mirror_for("<html>Sign in</html>", "DiffCode-Setup-x64.exe", false).is_err());
        // No notes: none shown.
        let bare = r#"{"version":"0.18.1","files":{"DiffCode-Setup-x64.exe":"u"}}"#;
        let r = parse_mirror_for(bare, "DiffCode-Setup-x64.exe", false).unwrap().unwrap();
        assert_eq!((r.page.as_str(), r.notes.len()), ("https://github.com/ihou/DiffCode/releases/tag/v0.18.1", 0));
    }

    #[test]
    fn github_answers_when_our_copy_cannot_be_read() {
        let github = r#"{"tag_name":"v0.18.0","assets":[{"name":"DiffCode-Setup-x64.exe"},{"name":"DiffCode-linux-x86_64.tar.gz"},{"name":"DiffCode-linux-aarch64.tar.gz"}]}"#;
        let fake = |mirror: Result<&'static str, &'static str>, hub: Result<&'static str, &'static str>| -> HttpGet {
            std::sync::Arc::new(move |url: &str| {
                let answer = if url == MIRROR { mirror } else { hub };
                answer.map(str::to_string).map_err(str::to_string)
            })
        };
        // Our copy answers: GitHub is not asked, and Download fetches the package from the copy.
        let r = latest_release(&fake(Ok(MIRRORED), Err("not asked"))).unwrap();
        if package() != "DiffCode-linux-aarch64.tar.gz" {
            assert!(r.unwrap().download.is_some());
        }
        // Our copy is out of reach: GitHub's release, whose Download opens the page.
        let r = latest_release(&fake(Err("could not connect to the server"), Ok(github))).unwrap().unwrap();
        assert_eq!((r.version.as_str(), r.download), ("0.18.0", None));
        // Neither: what our copy said.
        assert_eq!(latest_release(&fake(Err("could not connect to the server"), Err("the secure connection failed"))), Err("could not connect to the server".into()));
    }
}

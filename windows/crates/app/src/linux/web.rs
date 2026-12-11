//! Fetching a page from the web, for the update check: through curl or wget, whichever the system has (desktop
//! distributions ship at least one), so DiffCode carries no TLS stack of its own.

use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use diffcode_ui::core::lang::l;

/// The program that fetches, when the system has one.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct WebTool {
    program: PathBuf,
    wget: bool,
}

impl WebTool {
    /// curl, else wget, from the PATH.
    pub fn find() -> Option<WebTool> {
        let path = std::env::var_os("PATH")?;
        let dirs: Vec<PathBuf> = std::env::split_paths(&path).collect();
        ["curl", "wget"].into_iter().find_map(|name| {
            let program = dirs.iter().map(|d| d.join(name)).find(|p| is_program(p))?;
            Some(WebTool { program, wget: name == "wget" })
        })
    }

    /// The body of `url`, which must answer 200 with text.
    pub fn get(&self, url: &str) -> Result<String, String> {
        let body = self.fetch(url, "Accept: application/vnd.github+json", 4 << 20)?;
        String::from_utf8(body).map_err(|_| "reply is not text".into())
    }

    /// Saves `url`'s body to `path` (an update's package, #67), telling `progress` how much is written as it comes.
    pub fn download(&self, url: &str, path: &Path, progress: &dyn Fn(u64, Option<u64>)) -> Result<(), String> {
        use std::io::Read;
        let mut child = Command::new(&self.program)
            .args(self.download_arguments(url, path))
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|e| e.to_string())?;
        let written = || std::fs::metadata(path).map_or(0, |m| m.len());
        let status = loop {
            if let Some(status) = child.try_wait().map_err(|e| e.to_string())? {
                break status;
            }
            progress(written(), None);
            std::thread::sleep(std::time::Duration::from_millis(100));
        };
        let mut errors = String::new();
        if let Some(mut stderr) = child.stderr.take() {
            let _ = stderr.read_to_string(&mut errors);
        }
        if !status.success() {
            return Err(self.failure(status.code(), &errors));
        }
        progress(written(), None);
        Ok(())
    }

    fn download_arguments(&self, url: &str, path: &Path) -> Vec<String> {
        let agent = format!("DiffCode/{}", env!("CARGO_PKG_VERSION"));
        let path = path.to_string_lossy().into_owned();
        if self.wget {
            ["--quiet", "--tries=1", "--timeout=30", "--max-redirect=5"]
                .map(String::from)
                .into_iter()
                .chain([format!("--user-agent={agent}"), format!("--output-document={path}"), url.into()])
                .collect()
        } else {
            ["--silent", "--show-error", "--fail", "--location", "--connect-timeout", "20", "--max-time", "900"]
                .map(String::from)
                .into_iter()
                .chain(["--user-agent".into(), agent, "--output".into(), path, url.into()])
                .collect()
        }
    }

    /// A picture of a Markdown page.
    pub fn picture(&self, url: &str) -> Result<Vec<u8>, String> {
        self.fetch(url, "Accept: image/*", 25 << 20)
    }

    fn fetch(&self, url: &str, accept: &str, limit: usize) -> Result<Vec<u8>, String> {
        let output = Command::new(&self.program)
            .args(self.arguments(url, accept, limit))
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .output()
            .map_err(|e| e.to_string())?;
        if !output.status.success() {
            return Err(self.failure(output.status.code(), &String::from_utf8_lossy(&output.stderr)));
        }
        if output.stdout.len() > limit {
            return Err("reply too large".into());
        }
        Ok(output.stdout)
    }

    fn arguments(&self, url: &str, accept: &str, limit: usize) -> Vec<String> {
        let agent = format!("DiffCode/{}", env!("CARGO_PKG_VERSION"));
        if self.wget {
            ["--quiet", "--tries=1", "--timeout=20", "--max-redirect=5"]
                .map(String::from)
                .into_iter()
                .chain([format!("--header={accept}"), format!("--user-agent={agent}"), "--output-document=-".into(), url.into()])
                .collect()
        } else {
            ["--silent", "--show-error", "--fail", "--location", "--max-time", "20", "--max-filesize"]
                .map(String::from)
                .into_iter()
                .chain([limit.to_string(), "--header".into(), accept.into(), "--user-agent".into(), agent, url.into()])
                .collect()
        }
    }

    /// Why the fetch failed, in a few words: curl says it itself; wget, quiet, only has its exit status.
    fn failure(&self, code: Option<i32>, errors: &str) -> String {
        if !self.wget {
            let text = errors.trim().trim_start_matches("curl: ").trim();
            if !text.is_empty() {
                return text.lines().next().unwrap_or(text).to_string();
            }
        }
        match (self.wget, code) {
            (true, Some(4)) => l("could not connect to the server", "无法连接到服务器"),
            (true, Some(5)) => l("the secure connection failed", "安全连接失败"),
            (true, Some(8)) => l("the server answered with an error", "服务器返回了错误"),
            (_, code) => {
                let name = self.program.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
                let code = code.map_or_else(|| "-".to_string(), |c| c.to_string());
                l(&format!("{name} exited with status {code}"), &format!("{name} 退出，状态码 {code}"))
            }
        }
    }
}

fn is_program(path: &Path) -> bool {
    use std::os::unix::fs::PermissionsExt;
    std::fs::metadata(path).is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn asks_each_tool_for_the_page_alone() {
        let curl = WebTool { program: "/usr/bin/curl".into(), wget: false };
        let args = curl.arguments("https://api.github.com/x", "Accept: image/*", 1000);
        assert!(args.contains(&"--fail".to_string()) && args.contains(&"--location".to_string()));
        assert!(args.windows(2).any(|pair| pair == ["--max-filesize", "1000"]) && args.contains(&"Accept: image/*".to_string()));
        assert_eq!(args.last().map(String::as_str), Some("https://api.github.com/x"));
        let wget = WebTool { program: "/usr/bin/wget".into(), wget: true };
        let args = wget.arguments("https://api.github.com/x", "Accept: image/*", 1000);
        assert!(args.contains(&"--output-document=-".to_string()) && args.contains(&"--header=Accept: image/*".to_string()));
        assert_eq!(args.last().map(String::as_str), Some("https://api.github.com/x"));
    }

    #[test]
    fn downloads_go_to_the_file_named() {
        let curl = WebTool { program: "/usr/bin/curl".into(), wget: false };
        let args = curl.download_arguments("https://example.com/p.tar.gz", Path::new("/tmp/d/p.tar.gz.part"));
        assert!(args.windows(2).any(|pair| pair == ["--output", "/tmp/d/p.tar.gz.part"]) && args.contains(&"--fail".to_string()));
        assert_eq!(args.last().map(String::as_str), Some("https://example.com/p.tar.gz"));
        let wget = WebTool { program: "/usr/bin/wget".into(), wget: true };
        let args = wget.download_arguments("https://example.com/p.tar.gz", Path::new("/tmp/d/p.tar.gz.part"));
        assert!(args.contains(&"--output-document=/tmp/d/p.tar.gz.part".to_string()));
    }

    #[test]
    fn failures_read_as_a_short_reason() {
        let curl = WebTool { program: "/usr/bin/curl".into(), wget: false };
        assert_eq!(curl.failure(Some(6), "curl: (6) Could not resolve host: api.github.com\n"), "(6) Could not resolve host: api.github.com");
        assert!(curl.failure(Some(7), "").contains("curl"));
        let wget = WebTool { program: "/usr/bin/wget".into(), wget: true };
        assert_eq!(wget.failure(Some(5), ""), l("the secure connection failed", "安全连接失败"));
        assert!(wget.failure(Some(1), "").contains("wget"));
    }

    #[test]
    fn a_page_comes_back_through_the_tool() {
        // A stand-in for curl that prints a fixed reply, and one that fails.
        let dir = std::env::temp_dir().join(format!("diffcode-web-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let make = |name: &str, script: &str| {
            use std::os::unix::fs::PermissionsExt;
            let p = dir.join(name);
            std::fs::write(&p, script).unwrap();
            std::fs::set_permissions(&p, std::fs::Permissions::from_mode(0o755)).unwrap();
            p
        };
        let ok = WebTool { program: make("ok", "#!/bin/sh\nprintf '{\"tag_name\":\"v9.9.9\"}'\n"), wget: false };
        assert_eq!(ok.get("https://example.com").unwrap(), r#"{"tag_name":"v9.9.9"}"#);
        let bad = WebTool { program: make("bad", "#!/bin/sh\necho 'curl: (22) The requested URL returned error: 403' >&2\nexit 22\n"), wget: false };
        assert_eq!(bad.get("https://example.com").unwrap_err(), "(22) The requested URL returned error: 403");
        let _ = std::fs::remove_dir_all(&dir);
    }
}

//! Settings → Network proxy (#66): the proxy git on this computer reaches remotes through. HTTP and HTTPS remotes get
//! it as `http.proxy`; SSH remotes as a ProxyCommand that relays through it: on Windows the `connect` Git for Windows
//! carries, elsewhere DiffCode itself (`DiffCode --proxy-relay %h %p`, the proxy in DIFFCODE_PROXY_RELAY), since the
//! netcats systems have differ (the Mac's takes only HTTP/1.0 replies, some have no proxy option at all). Someone who
//! already tells git how to run ssh (GIT_SSH, GIT_SSH_COMMAND, core.sshCommand) keeps their own way.

use std::io::{self, Read, Write};
use std::net::{Shutdown, TcpStream, ToSocketAddrs};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::{Mutex, OnceLock};
use std::time::Duration;

static PROXY: Mutex<Option<String>> = Mutex::new(None);

/// Where DiffCode relaying an ssh connection finds the proxy: in its environment, which git and ssh pass on.
pub const RELAY_ENV: &str = "DIFFCODE_PROXY_RELAY";

/// Sets the proxy every later git on this computer uses; None: git's own settings and the environment's, as before.
pub fn set_proxy(proxy: Option<&str>) {
    if let Ok(mut p) = PROXY.lock() {
        *p = proxy.map(str::trim).filter(|p| !p.is_empty()).map(str::to_string);
    }
}

pub fn proxy() -> Option<String> {
    PROXY.lock().ok().and_then(|p| p.clone())
}

/// The options that send `command` (git's arguments) in `dir` through the proxy, to go before it; none when no proxy
/// is set. The ssh relay only for the commands that reach a remote, after asking whether the repository sets its own.
pub fn git_args(dir: &Path, git: &Path, environment: &[(String, String)], command: &[String]) -> Vec<String> {
    let Some(proxy) = proxy() else { return Vec::new() };
    let mut args = vec!["-c".to_string(), format!("http.proxy={proxy}")];
    let own_ssh_in_environment = environment.iter().any(|(k, _)| k == "GIT_SSH_COMMAND" || k == "GIT_SSH");
    if let (Some(relay), false, true) = (relay(), own_ssh_in_environment, reaches_a_remote(command)) {
        if let Some(command) = ssh_command(&proxy, relay) {
            if !sets_own_ssh(dir, git, environment) {
                args.push("-c".into());
                args.push(format!("core.sshCommand={command}"));
            }
        }
    }
    args
}

/// Whether git's arguments are a command that talks to a remote.
fn reaches_a_remote(command: &[String]) -> bool {
    let mut words = command.iter();
    while let Some(word) = words.next() {
        match word.as_str() {
            // Options before the command, with their values.
            "-c" | "-C" => {
                words.next();
            }
            w if w.starts_with('-') => {}
            w => return matches!(w, "fetch" | "pull" | "push" | "ls-remote" | "clone" | "remote" | "submodule"),
        }
    }
    false
}

/// Whether the repository's git config (any level) sets core.sshCommand.
fn sets_own_ssh(dir: &Path, git: &Path, environment: &[(String, String)]) -> bool {
    let mut c = Command::new(git);
    c.args(["config", "--get", "core.sshCommand"]).current_dir(dir).env_clear().envs(environment.iter().map(|(k, v)| (k, v)));
    c.stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null());
    crate::git::hide_console(&mut c);
    c.output().is_ok_and(|o| o.status.success() && !o.stdout.iter().all(u8::is_ascii_whitespace))
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Kind {
    Http,
    Socks5,
    Socks4,
}

/// A proxy address as git takes it, `[scheme://][user[:password]@]host[:port]`: its kind and host:port (git's
/// default port, 1080, when it names none). None for a scheme no relay speaks.
fn parse(proxy: &str) -> Option<(Kind, String)> {
    let (scheme, rest) = proxy.split_once("://").unwrap_or(("http", proxy));
    let kind = match scheme.to_ascii_lowercase().as_str() {
        "http" | "https" => Kind::Http,
        "socks" | "socks5" | "socks5h" => Kind::Socks5,
        "socks4" | "socks4a" => Kind::Socks4,
        _ => return None,
    };
    let rest = rest.split('/').next().unwrap_or("");
    let host = rest.rsplit_once('@').map_or(rest, |(_, h)| h);
    if host.is_empty() || host.contains(char::is_whitespace) {
        return None;
    }
    let has_port = host.rsplit_once(':').is_some_and(|(h, p)| !h.ends_with(':') && !p.is_empty() && p.chars().all(|c| c.is_ascii_digit()));
    Some((kind, if has_port { host.to_string() } else { format!("{host}:1080") }))
}

/// The user name and password in a proxy address, percent-decoded.
fn credentials(proxy: &str) -> Option<(String, String)> {
    let rest = proxy.split_once("://").map_or(proxy, |(_, r)| r);
    let rest = rest.split('/').next().unwrap_or("");
    let (user, _) = rest.rsplit_once('@')?;
    let (name, password) = user.split_once(':').unwrap_or((user, ""));
    Some((percent_decode(name), percent_decode(password)))
}

fn percent_decode(s: &str) -> String {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        let escaped = (b[i] == b'%').then(|| b.get(i + 1..i + 3)).flatten().and_then(|h| std::str::from_utf8(h).ok()).and_then(|h| u8::from_str_radix(h, 16).ok());
        match escaped {
            Some(v) => {
                out.push(v);
                i += 3;
            }
            None => {
                out.push(b[i]);
                i += 1;
            }
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// The proxy for messages, any password left out.
fn without_password(proxy: &str) -> String {
    let (scheme, rest) = proxy.split_once("://").unwrap_or(("", proxy));
    let host = rest.rsplit_once('@').map_or(rest, |(_, h)| h);
    if scheme.is_empty() { host.to_string() } else { format!("{scheme}://{host}") }
}

/// A program that relays ssh's connection through a proxy.
#[derive(Clone, Debug, PartialEq, Eq)]
enum Relay {
    /// DiffCode itself: `--proxy-relay %h %p`, reading the proxy from RELAY_ENV.
    Own(PathBuf),
    /// connect.c, which Git for Windows carries: -S host:port (SOCKS) or -H host:port (HTTP).
    Connect(PathBuf),
}

/// The ProxyCommand-carrying ssh git runs for SSH remotes. Git runs it through a shell, and ssh the ProxyCommand
/// through another: the program's path is single-quoted for ssh's shell, `%` doubled for ssh's own expansion, and
/// `\`, `"`, `$` and `` ` `` escaped for the double quotes around it all in git's shell.
fn ssh_command(proxy: &str, relay: &Relay) -> Option<String> {
    let (kind, at) = parse(proxy)?;
    let quoted = |p: &Path| format!("'{}'", p.to_string_lossy().replace('\\', "/").replace('%', "%%").replace('\'', "'\\''"));
    let relay = match relay {
        Relay::Own(p) => format!("{} --proxy-relay %h %p", quoted(p)),
        Relay::Connect(p) => format!("{} {} {at} %h %p", quoted(p), match kind { Kind::Http => "-H", Kind::Socks5 => "-S", Kind::Socks4 => "-4 -S" }),
    };
    let mut for_shell = String::with_capacity(relay.len());
    for c in relay.chars() {
        if matches!(c, '\\' | '"' | '$' | '`') {
            for_shell.push('\\');
        }
        for_shell.push(c);
    }
    Some(format!("ssh -o \"ProxyCommand={for_shell}\""))
}

/// The relay this system has, looked for once.
fn relay() -> Option<&'static Relay> {
    static FOUND: OnceLock<Option<Relay>> = OnceLock::new();
    FOUND.get_or_init(find_relay).as_ref()
}

fn find_relay() -> Option<Relay> {
    if cfg!(windows) {
        // Git for Windows: <root>\cmd\git.exe (or <root>\mingw64\bin\git.exe), with <root>\mingw64\bin\connect.exe.
        let git = crate::git::executable();
        return git.ancestors().skip(1).take(3).map(|d| d.join("mingw64").join("bin").join("connect.exe")).find(|p| p.exists()).map(Relay::Connect);
    }
    own_executable().map(Relay::Own)
}

/// This program's file. On Linux, after an update replaced it in place, the kernel names it "… (deleted)": the new
/// file at the same path relays just as well.
fn own_executable() -> Option<PathBuf> {
    let exe = std::env::current_exe().ok()?;
    let text = exe.to_string_lossy();
    Some(text.strip_suffix(" (deleted)").map(PathBuf::from).unwrap_or(exe))
}

// MARK: DiffCode as ssh's ProxyCommand

/// `DiffCode --proxy-relay <host> <port>`, ssh's ProxyCommand: connects to host:port through the proxy in RELAY_ENV
/// and passes bytes between it and stdin/stdout until either side ends. The exit status, when these are the arguments.
pub fn relay_main(args: &[String]) -> Option<i32> {
    if args.get(1).map(String::as_str) != Some("--proxy-relay") {
        return None;
    }
    let (Some(host), Some(port)) = (args.get(2), args.get(3).and_then(|p| p.parse::<u16>().ok())) else {
        eprintln!("usage: DiffCode --proxy-relay <host> <port>");
        return Some(2);
    };
    let Some(proxy) = std::env::var(RELAY_ENV).ok().map(|p| p.trim().to_string()).filter(|p| !p.is_empty()) else {
        eprintln!("DiffCode: no proxy in {RELAY_ENV}");
        return Some(2);
    };
    let stream = match open(&proxy, host, port) {
        Ok(s) => s,
        Err(e) => {
            eprintln!("DiffCode: could not reach {host}:{port} through the proxy {}: {e}", without_password(&proxy));
            return Some(1);
        }
    };
    Some(if pump(stream, io::stdin(), io::stdout()).is_ok() { 0 } else { 1 })
}

/// A connection to host:port through the proxy, its handshake done.
fn open(proxy: &str, host: &str, port: u16) -> io::Result<TcpStream> {
    let fail = |kind: io::ErrorKind, m: String| io::Error::new(kind, m);
    let (kind, at) = parse(proxy).ok_or_else(|| fail(io::ErrorKind::InvalidInput, "not a proxy address (http://, socks5://, socks4://)".into()))?;
    let mut last = fail(io::ErrorKind::NotFound, "the proxy's name gave no address".into());
    let mut stream = None;
    for address in at.to_socket_addrs()? {
        match TcpStream::connect_timeout(&address, Duration::from_secs(15)) {
            Ok(s) => {
                stream = Some(s);
                break;
            }
            Err(e) => last = e,
        }
    }
    let mut s = stream.ok_or(last)?;
    s.set_read_timeout(Some(Duration::from_secs(30)))?;
    let refused = |m: String| fail(io::ErrorKind::ConnectionRefused, m);
    match kind {
        Kind::Http => {
            let mut request = format!("CONNECT {host}:{port} HTTP/1.1\r\nHost: {host}:{port}\r\n");
            if let Some((name, password)) = credentials(proxy) {
                request += &format!("Proxy-Authorization: Basic {}\r\n", base64(format!("{name}:{password}").as_bytes()));
            }
            request += "\r\n";
            s.write_all(request.as_bytes())?;
            // The reply's head, a byte at a time: what follows it is the remote's.
            let mut head = Vec::new();
            let mut byte = [0u8; 1];
            while !head.ends_with(b"\r\n\r\n") && !head.ends_with(b"\n\n") {
                if s.read(&mut byte)? == 0 || head.len() > 16 * 1024 {
                    return Err(refused("the proxy closed the connection".into()));
                }
                head.push(byte[0]);
            }
            let text = String::from_utf8_lossy(&head);
            let status = text.lines().next().unwrap_or("").trim().to_string();
            let code = status.split_whitespace().nth(1).unwrap_or("");
            if !(status.starts_with("HTTP/1.") && code.starts_with('2')) {
                return Err(refused(format!("the proxy answered {status}")));
            }
        }
        Kind::Socks5 => {
            let login = credentials(proxy);
            s.write_all(if login.is_some() { &[5, 2, 0, 2] } else { &[5, 1, 0] })?;
            let mut chosen = [0u8; 2];
            s.read_exact(&mut chosen)?;
            match (chosen, &login) {
                ([5, 0], _) => {}
                ([5, 2], Some((name, password))) => {
                    let mut auth = vec![1, name.len().min(255) as u8];
                    auth.extend(name.bytes().take(255));
                    auth.push(password.len().min(255) as u8);
                    auth.extend(password.bytes().take(255));
                    s.write_all(&auth)?;
                    let mut ok = [0u8; 2];
                    s.read_exact(&mut ok)?;
                    if ok[1] != 0 {
                        return Err(refused("the proxy did not take the user name and password".into()));
                    }
                }
                _ => return Err(refused("the proxy asks for a login DiffCode cannot give".into())),
            }
            // The name, not an address: the proxy looks it up, as socks5h:// asks.
            let mut request = vec![5, 1, 0, 3, host.len().min(255) as u8];
            request.extend(host.bytes().take(255));
            request.extend(port.to_be_bytes());
            s.write_all(&request)?;
            let mut head = [0u8; 4];
            s.read_exact(&mut head)?;
            if head[1] != 0 {
                return Err(refused(format!("the proxy could not connect (SOCKS5 reply {})", head[1])));
            }
            let rest = match head[3] {
                1 => 4 + 2,
                4 => 16 + 2,
                3 => {
                    let mut n = [0u8; 1];
                    s.read_exact(&mut n)?;
                    n[0] as usize + 2
                }
                _ => return Err(refused("the proxy's reply made no sense".into())),
            };
            s.read_exact(&mut vec![0u8; rest])?;
        }
        Kind::Socks4 => {
            // SOCKS4a: the name goes to the proxy, after an address that says so.
            let mut request = vec![4, 1];
            request.extend(port.to_be_bytes());
            request.extend([0, 0, 0, 1]);
            request.extend(credentials(proxy).map(|(name, _)| name).unwrap_or_default().bytes());
            request.push(0);
            request.extend(host.bytes());
            request.push(0);
            s.write_all(&request)?;
            let mut reply = [0u8; 8];
            s.read_exact(&mut reply)?;
            if reply[1] != 0x5A {
                return Err(refused(format!("the proxy could not connect (SOCKS4 reply {})", reply[1])));
            }
        }
    }
    s.set_read_timeout(None)?;
    Ok(s)
}

fn base64(bytes: &[u8]) -> String {
    const TABLE: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for chunk in bytes.chunks(3) {
        let n = chunk.iter().enumerate().fold(0u32, |n, (i, &b)| n | (b as u32) << (16 - 8 * i));
        for i in 0..4 {
            out.push(if i <= chunk.len() { TABLE[(n >> (18 - 6 * i) & 63) as usize] as char } else { '=' });
        }
    }
    out
}

/// Bytes both ways between the connection and ssh's pipes, until the remote or ssh ends.
fn pump(stream: TcpStream, mut input: impl Read + Send + 'static, mut output: impl Write) -> io::Result<()> {
    let mut to_remote = stream.try_clone()?;
    std::thread::spawn(move || {
        let _ = io::copy(&mut input, &mut to_remote);
        let _ = to_remote.shutdown(Shutdown::Write);
    });
    let mut from_remote = stream;
    let mut buffer = [0u8; 32 * 1024];
    loop {
        let n = from_remote.read(&mut buffer)?;
        if n == 0 {
            return output.flush();
        }
        output.write_all(&buffer[..n])?;
        output.flush()?;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn knows_the_commands_that_reach_a_remote() {
        let words = |s: &str| s.split(' ').map(String::from).collect::<Vec<_>>();
        assert!(reaches_a_remote(&words("fetch --prune origin")));
        assert!(reaches_a_remote(&words("-c core.quotepath=false push -u origin main")));
        assert!(!reaches_a_remote(&words("status --porcelain")));
        assert!(!reaches_a_remote(&words("-c remote.origin.url=x log")));
        assert!(!reaches_a_remote(&[]));
    }

    #[test]
    fn reads_proxy_addresses_as_git_does() {
        assert_eq!(parse("http://127.0.0.1:7890"), Some((Kind::Http, "127.0.0.1:7890".into())));
        assert_eq!(parse("127.0.0.1:7890"), Some((Kind::Http, "127.0.0.1:7890".into())));
        assert_eq!(parse("socks5h://user:secret@proxy.lan:1086/"), Some((Kind::Socks5, "proxy.lan:1086".into())));
        assert_eq!(parse("socks4://proxy.lan"), Some((Kind::Socks4, "proxy.lan:1080".into())));
        assert_eq!(parse("http://[::1]:8080"), Some((Kind::Http, "[::1]:8080".into())));
        assert_eq!(parse("ftp://proxy.lan:21"), None);
        assert_eq!(parse("http://"), None);
        assert_eq!(credentials("http://ann:p%40ss@proxy.lan:8080"), Some(("ann".into(), "p@ss".into())));
        assert_eq!(credentials("socks5://proxy.lan:1080"), None);
        assert_eq!(without_password("http://ann:secret@proxy.lan:8080"), "http://proxy.lan:8080");
        assert_eq!(base64(b"ab"), "YWI=");
        assert_eq!(base64(b"abc"), "YWJj");
    }

    #[test]
    fn ssh_relays_through_the_proxy() {
        let own = Relay::Own("/Applications/DiffCode.app/Contents/MacOS/DiffCode".into());
        assert_eq!(
            ssh_command("http://127.0.0.1:7890", &own).unwrap(),
            "ssh -o \"ProxyCommand='/Applications/DiffCode.app/Contents/MacOS/DiffCode' --proxy-relay %h %p\""
        );
        // A path git's shell, ssh's expansion and ssh's shell would each read something into.
        let odd = Relay::Own("/opt/a$b/50%/it's/DiffCode".into());
        assert_eq!(ssh_command("socks5://h:1", &odd).unwrap(), "ssh -o \"ProxyCommand='/opt/a\\$b/50%%/it'\\\\''s/DiffCode' --proxy-relay %h %p\"");
        let connect = Relay::Connect("C:\\Program Files\\Git\\mingw64\\bin\\connect.exe".into());
        assert_eq!(
            ssh_command("socks5://127.0.0.1:1080", &connect).unwrap(),
            "ssh -o \"ProxyCommand='C:/Program Files/Git/mingw64/bin/connect.exe' -S 127.0.0.1:1080 %h %p\""
        );
        assert_eq!(
            ssh_command("http://127.0.0.1:7890", &connect).unwrap(),
            "ssh -o \"ProxyCommand='C:/Program Files/Git/mingw64/bin/connect.exe' -H 127.0.0.1:7890 %h %p\""
        );
        assert!(ssh_command("ftp://x:1", &own).is_none());
    }

    /// A proxy on this computer that answers one connection as `answer` does, then echoes what comes after the
    /// handshake; what the relay sent in the handshake comes back on the channel.
    fn fake_proxy(answer: fn(&mut TcpStream) -> Vec<u8>) -> (String, std::sync::mpsc::Receiver<Vec<u8>>) {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let (tx, rx) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            let (mut c, _) = listener.accept().unwrap();
            tx.send(answer(&mut c)).unwrap();
            let mut b = [0u8; 1024];
            while let Ok(n) = c.read(&mut b) {
                if n == 0 || c.write_all(&b[..n]).is_err() {
                    break;
                }
            }
        });
        (format!("127.0.0.1:{port}"), rx)
    }

    fn talk(proxy: &str) -> String {
        let mut s = open(proxy, "github.com", 22).unwrap();
        s.write_all(b"SSH-2.0-test\r\n").unwrap();
        let mut back = [0u8; 14];
        s.read_exact(&mut back).unwrap();
        String::from_utf8_lossy(&back).into_owned()
    }

    #[test]
    fn relays_through_an_http_proxy_that_answers_http_1_1() {
        let (at, sent) = fake_proxy(|c| {
            let mut head = Vec::new();
            let mut b = [0u8; 1];
            while !head.ends_with(b"\r\n\r\n") {
                c.read_exact(&mut b).unwrap();
                head.push(b[0]);
            }
            c.write_all(b"HTTP/1.1 200 Connection established\r\nProxy-Agent: test\r\n\r\n").unwrap();
            head
        });
        assert_eq!(talk(&format!("http://ann:p%40ss@{at}")), "SSH-2.0-test\r\n");
        let head = String::from_utf8(sent.recv().unwrap()).unwrap();
        assert!(head.starts_with("CONNECT github.com:22 HTTP/1.1\r\n"), "{head}");
        assert!(head.contains(&format!("Proxy-Authorization: Basic {}\r\n", base64(b"ann:p@ss"))), "{head}");
    }

    #[test]
    fn relays_through_a_socks5_proxy() {
        let (at, sent) = fake_proxy(|c| {
            let mut greeting = [0u8; 3];
            c.read_exact(&mut greeting).unwrap();
            c.write_all(&[5, 0]).unwrap();
            let mut request = vec![0u8; 5 + "github.com".len() + 2];
            c.read_exact(&mut request).unwrap();
            c.write_all(&[5, 0, 0, 1, 127, 0, 0, 1, 0, 22]).unwrap();
            [greeting.to_vec(), request].concat()
        });
        assert_eq!(talk(&format!("socks5h://{at}")), "SSH-2.0-test\r\n");
        assert_eq!(sent.recv().unwrap(), [&[5u8, 1, 0, 5, 1, 0, 3, 10][..], b"github.com", &[0, 22]].concat());
    }

    #[test]
    fn says_why_a_proxy_refused() {
        let (at, _) = fake_proxy(|c| {
            let mut b = [0u8; 256];
            let n = c.read(&mut b).unwrap();
            c.write_all(b"HTTP/1.1 403 Forbidden\r\n\r\n").unwrap();
            b[..n].to_vec()
        });
        let e = open(&format!("http://{at}"), "github.com", 22).unwrap_err();
        assert!(e.to_string().contains("403 Forbidden"), "{e}");
    }

    /// One test for everything that sets the proxy, which every git in the process sees (harmless to the other tests:
    /// nothing in them goes over the network).
    #[test]
    fn git_goes_through_the_proxy_set_unless_it_has_its_own_ssh() {
        let dir = crate::working_tree::tests::repo();
        let git = crate::git::executable();
        let env: Vec<(String, String)> = std::env::vars().filter(|(k, _)| !k.starts_with("GIT_")).collect();
        let fetch = ["fetch".to_string(), "--all".to_string()];
        let status = ["status".to_string()];
        set_proxy(None);
        assert!(git_args(dir.path(), &git, &env, &fetch).is_empty());
        set_proxy(Some("  http://127.0.0.1:7890 "));
        let seen = crate::git::cmd(dir.path(), ["config", "--get", "http.proxy"]).run();
        assert_eq!(seen.map(|o| String::from_utf8_lossy(&o).trim().to_string()).ok().as_deref(), Some("http://127.0.0.1:7890"));
        let args = git_args(dir.path(), &git, &env, &fetch);
        assert_eq!(&args[..2], ["-c", "http.proxy=http://127.0.0.1:7890"]);
        if relay().is_some() {
            assert!(args.iter().any(|a| a.starts_with("core.sshCommand=ssh -o \"ProxyCommand=")), "{args:?}");
        }
        // A command that stays on this computer: no ssh, and nothing asked.
        assert_eq!(git_args(dir.path(), &git, &env, &status).len(), 2);
        // Its own way to run ssh: left alone.
        let mut own_env = env.clone();
        own_env.push(("GIT_SSH_COMMAND".into(), "ssh -i deploy_key".into()));
        assert_eq!(git_args(dir.path(), &git, &own_env, &fetch).len(), 2);
        let own = crate::working_tree::tests::repo();
        crate::working_tree::tests::sh(own.path(), &["config", "core.sshCommand", "ssh -i deploy_key"]);
        assert_eq!(git_args(own.path(), &git, &env, &fetch).len(), 2);
        set_proxy(Some(" "));
        assert!(proxy().is_none());
    }
}

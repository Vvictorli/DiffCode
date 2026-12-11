//! Where commits are (#82): which are on no remote yet, which branches hold one, and whether GitHub hosts the
//! repository (and so knows its authors' pictures).

use std::collections::{HashMap, HashSet};
use std::path::Path;

use crate::git;
use crate::ref_edits::web_location;

/// At most this many commits are read as not pushed: a long local history (an import not pushed yet) stays cheap.
pub const UNPUSHED_LIMIT: usize = 10_000;

/// The commits on a local branch (or HEAD) that no remote branch has: what pushing would send somewhere. Empty for a
/// repository with no remote, where every commit would stand out and none would mean anything.
pub fn unpushed_commits(dir: &Path, remotes: &HashMap<String, String>) -> HashSet<String> {
    if remotes.is_empty() {
        return HashSet::new();
    }
    let limit = format!("--max-count={UNPUSHED_LIMIT}");
    let out = git::run_string(dir, ["rev-list", limit.as_str(), "HEAD", "--branches", "--not", "--remotes", "--"]).unwrap_or_default();
    out.lines().map(str::trim).filter(|l| !l.is_empty()).map(String::from).collect()
}

/// The branches that hold `hash`, local ones first, by their short names ("main", "origin/main").
pub fn branches_containing(dir: &Path, hash: &str) -> Vec<String> {
    let out = git::run_string(dir, ["for-each-ref", "--contains", hash, "--format=%(refname)", "refs/heads", "refs/remotes"]).unwrap_or_default();
    parse_branch_refs(&out)
}

/// `for-each-ref --format=%(refname)`: local branches, then remote ones, without a remote's HEAD.
pub fn parse_branch_refs(text: &str) -> Vec<String> {
    let (mut local, mut remote) = (Vec::new(), Vec::new());
    for line in text.lines().map(str::trim) {
        if let Some(name) = line.strip_prefix("refs/heads/") {
            local.push(name.to_string());
        } else if let Some(name) = line.strip_prefix("refs/remotes/") {
            if !name.ends_with("/HEAD") {
                remote.push(name.to_string());
            }
        }
    }
    local.extend(remote);
    local
}

/// Whether a remote is on github.com, which shows an author's picture for a commit email without signing in.
pub fn is_on_github(remotes: &HashMap<String, String>) -> bool {
    remotes.values().any(|url| web_location(url).is_some_and(|(host, _)| host.eq_ignore_ascii_case("github.com")))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::working_tree::tests::sh;

    fn commit(root: &Path, text: &str) -> String {
        std::fs::write(root.join("file.txt"), format!("{text}\n")).unwrap();
        sh(root, &["add", "-A"]);
        sh(root, &["commit", "-q", "-m", text]);
        sh(root, &["rev-parse", "HEAD"]).trim().to_string()
    }

    /// A clone of a bare repository with one commit pushed.
    fn clone() -> (tempfile::TempDir, std::path::PathBuf) {
        let dir = tempfile::tempdir().unwrap();
        let base = dir.path();
        sh(base, &["init", "-q", "--bare", "-b", "main", "origin.git"]);
        sh(base, &["clone", "-q", "origin.git", "app"]);
        let app = base.join("app");
        for (key, value) in [("user.email", "test@example.com"), ("user.name", "Test Author"), ("commit.gpgsign", "false")] {
            sh(&app, &["config", key, value]);
        }
        commit(&app, "one");
        sh(&app, &["push", "-q", "origin", "HEAD:main"]);
        sh(&app, &["fetch", "-q"]);
        (dir, app)
    }

    #[test]
    fn unpushed_are_the_commits_no_remote_branch_has() {
        if !git::is_available() {
            return;
        }
        let (_dir, app) = clone();
        let pushed = sh(&app, &["rev-parse", "HEAD"]).trim().to_string();
        let two = commit(&app, "two");
        sh(&app, &["checkout", "-q", "-b", "feature/new"]);
        let three = commit(&app, "three");
        sh(&app, &["checkout", "-q", "main"]);

        let remotes = crate::ref_edits::remote_urls(&app);
        let unpushed = unpushed_commits(&app, &remotes);
        assert_eq!(unpushed, HashSet::from([two, three.clone()]), "on main and on a branch never pushed");
        assert!(!unpushed.contains(&pushed));
        assert!(unpushed_commits(&app, &HashMap::new()).is_empty(), "no remote: nothing stands out");

        sh(&app, &["push", "-q", "origin", "main"]);
        assert_eq!(unpushed_commits(&app, &remotes), HashSet::from([three]));
    }

    #[test]
    fn the_branches_that_hold_a_commit_local_ones_first() {
        if !git::is_available() {
            return;
        }
        let (_dir, app) = clone();
        let first = sh(&app, &["rev-parse", "HEAD"]).trim().to_string();
        sh(&app, &["branch", "topic"]);
        let second = commit(&app, "two");
        assert_eq!(branches_containing(&app, &first), ["main", "topic", "origin/main"]);
        assert_eq!(branches_containing(&app, &second), ["main"]);
        assert_eq!(parse_branch_refs("refs/remotes/origin/HEAD\nrefs/remotes/origin/x\nrefs/heads/y\n"), ["y", "origin/x"]);
    }

    #[test]
    fn github_is_told_by_the_remotes_host() {
        let of = |pairs: &[(&str, &str)]| pairs.iter().map(|(n, u)| (n.to_string(), u.to_string())).collect::<HashMap<_, _>>();
        assert!(is_on_github(&of(&[("origin", "git@github.com:me/app.git")])));
        assert!(is_on_github(&of(&[("upstream", "https://gitlab.com/x/y.git"), ("origin", "https://github.com/me/app")])));
        assert!(!is_on_github(&of(&[("origin", "https://gitlab.com/me/app.git")])));
        assert!(!is_on_github(&of(&[("origin", "git@git.example.com:github.com/app.git")])), "the host, not the path");
        assert!(!is_on_github(&HashMap::new()));
    }
}

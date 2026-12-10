//! A Linux computer, against the machine itself when it is named in the environment: `DIF_SSH_TEST_LINUX`
//! (`me@server`, or an alias from `~/.ssh/config`). Without it there is nothing to test against and every test
//! here returns.
//!
//! What is checked is that a Linux computer is served by the connection it always was — `exec /bin/sh`, with no
//! question asked of it and nothing left behind — and that a folder holding several repositories is offered as all
//! of them there too, since that scan is not Windows-only.

use diffcode_core::ssh::{self, Location, Target};

fn target() -> Option<Target> {
    let host = std::env::var("DIF_SSH_TEST_LINUX").ok()?;
    if host.is_empty() {
        return None;
    }
    Target::parse(&host)
}

#[test]
fn a_linux_computer_is_served_without_being_probed() {
    let Some(target) = target() else { return };
    // The shell starts and answers: `exec /bin/sh` works there, so nothing else is tried and nothing is asked.
    let reply = ssh::run(&target, "echo hello", None).expect("the shell there answers");
    assert_eq!(reply.status, 0, "{}", reply.error_text());
    assert_eq!(reply.output_text().trim(), "hello");
    // A command that ends in `exit` runs in a subshell, so it does not take the shell with it. This is the shape
    // of the one that adds a repository.
    let leaving = ssh::run(&target, "[ -d /tmp ] || exit 3; cd -- /tmp || exit 4; echo still-here", None).unwrap();
    assert_eq!(leaving.status, 0, "{}", leaving.error_text());
    assert_eq!(leaving.output_text().trim(), "still-here");
    let after = ssh::run(&target, "echo alive", None).expect("the shell survived `exit`");
    assert_eq!(after.output_text().trim(), "alive");
}

/// A folder there that holds several repositories is offered as all of them, as on Windows.
///
/// `DIF_SSH_TEST_LINUX_WORKSPACE` names one (`me@server:/tmp/dc-linux-test`); it must hold at least one repository
/// directly.
#[test]
fn a_linux_workspace_offers_the_repositories_inside_it() {
    let Some(target) = target() else { return };
    let Ok(workspace) = std::env::var("DIF_SSH_TEST_LINUX_WORKSPACE") else { return };
    let Some(typed) = ssh::Typed::parse(&workspace) else { panic!("not a folder: {workspace}") };
    assert!(!typed.from_home, "{workspace} must name a path, not a folder in the home one");
    let workspace = typed.path;
    let at = Location { target: target.clone(), path: workspace.clone() };
    let found = ssh::nested_repositories(&at, 3);
    assert!(!found.is_empty(), "nothing found in {workspace}");
    for repository in &found {
        let at = ssh::location(repository).unwrap_or_else(|| panic!("{repository:?}"));
        assert!(at.path.starts_with(&workspace), "{repository:?}");
        let reply = ssh::run(&target, &format!("cd -- {} && git rev-parse --show-toplevel", ssh::quote(&at.path)), None).unwrap();
        assert_eq!(reply.status, 0, "{repository:?}: {}", reply.error_text());
    }
}

//! Updating DiffCode in place on Linux (#67): the package is unpacked beside the download and installed where the
//! running copy came from — by the package's install.sh when that is where install.sh puts it (~/.local/bin), else by
//! putting the new program in the old one's place. The running copy keeps the file it has open; starting DiffCode
//! again starts the new one. (Built on the Mac too, for its tests: it needs only tar and sh.)
#![cfg_attr(not(target_os = "linux"), allow(dead_code))]

use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::Arc;

use diffcode_ui::core::lang::l;
use diffcode_ui::platform::UpdateInstall;

/// How this copy installs an update; None when it cannot write where it is (a system-wide copy): Download then saves
/// the package for the user to install.
pub fn installer() -> Option<UpdateInstall> {
    let exe = std::env::current_exe().ok()?;
    let home = PathBuf::from(std::env::var_os("HOME")?);
    let by_script = exe == home.join(".local/bin/DiffCode");
    if !by_script && !writable(exe.parent()?) {
        return None;
    }
    Some(Arc::new(move |package: &Path| install(package, &exe, by_script).map(|()| None)))
}

fn writable(dir: &Path) -> bool {
    use std::os::unix::ffi::OsStrExt;
    let Ok(path) = std::ffi::CString::new(dir.as_os_str().as_bytes()) else { return false };
    unsafe { libc::access(path.as_ptr(), libc::W_OK) == 0 }
}

/// Unpacks `package` (the release's DiffCode-linux-*.tar.gz, one DiffCode folder) and installs it over `exe`.
fn install(package: &Path, exe: &Path, by_script: bool) -> Result<(), String> {
    let dir = package.with_file_name("unpacked");
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    run(Command::new("tar").arg("-xzf").arg(package).arg("-C").arg(&dir))?;
    let folder = dir.join("DiffCode");
    let program = folder.join("DiffCode");
    if !program.is_file() {
        return Err(l("the package has no DiffCode in it", "安装包里没有 DiffCode"));
    }
    let script = folder.join("install.sh");
    if by_script && script.is_file() {
        return run(Command::new("sh").arg(&script).current_dir(&folder));
    }
    replace(&program, exe)
}

/// Puts `new` in `exe`'s place: copied beside it, then renamed over it, so that the name always holds a whole
/// program and the running copy keeps the one it started from.
fn replace(new: &Path, exe: &Path) -> Result<(), String> {
    use std::os::unix::fs::PermissionsExt;
    let name = exe.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_else(|| "DiffCode".into());
    let temp = exe.with_file_name(format!(".{name}.update"));
    let result = std::fs::copy(new, &temp)
        .and_then(|_| std::fs::set_permissions(&temp, std::fs::Permissions::from_mode(0o755)))
        .and_then(|()| std::fs::rename(&temp, exe));
    if result.is_err() {
        let _ = std::fs::remove_file(&temp);
    }
    result.map_err(|e| e.to_string())
}

/// Runs a step of the install; its last line of errors when it fails.
fn run(command: &mut Command) -> Result<(), String> {
    let output = command.stdin(Stdio::null()).output().map_err(|e| e.to_string())?;
    if output.status.success() {
        return Ok(());
    }
    let errors = String::from_utf8_lossy(&output.stderr);
    let program = command.get_program().to_string_lossy().into_owned();
    Err(match errors.lines().rev().map(str::trim).find(|l| !l.is_empty()) {
        Some(line) => format!("{program}: {line}"),
        None => format!("{program}: {}", output.status),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A package as linux.yml makes it: one DiffCode folder with the program and install.sh.
    fn package(dir: &Path, program: &str, script: &str) -> PathBuf {
        let folder = dir.join("pkg/DiffCode");
        std::fs::create_dir_all(&folder).unwrap();
        std::fs::write(folder.join("DiffCode"), program).unwrap();
        std::fs::write(folder.join("install.sh"), script).unwrap();
        let tar = dir.join("downloads/DiffCode-linux-x86_64.tar.gz");
        std::fs::create_dir_all(tar.parent().unwrap()).unwrap();
        let status = Command::new("tar").arg("-C").arg(dir.join("pkg")).arg("-czf").arg(&tar).arg("DiffCode").status().unwrap();
        assert!(status.success());
        tar
    }

    #[test]
    fn a_copy_elsewhere_gets_the_new_program_in_its_place() {
        use std::os::unix::fs::PermissionsExt;
        let dir = tempfile::tempdir().unwrap();
        let tar = package(dir.path(), "new program", "exit 1");
        let exe = dir.path().join("apps/DiffCode");
        std::fs::create_dir_all(exe.parent().unwrap()).unwrap();
        std::fs::write(&exe, "old program").unwrap();
        install(&tar, &exe, false).unwrap();
        assert_eq!(std::fs::read_to_string(&exe).unwrap(), "new program");
        assert_eq!(std::fs::metadata(&exe).unwrap().permissions().mode() & 0o777, 0o755);
        assert_eq!(std::fs::read_dir(exe.parent().unwrap()).unwrap().count(), 1, "nothing left beside it");
    }

    #[test]
    fn a_copy_install_sh_put_there_is_installed_by_the_new_install_sh() {
        let dir = tempfile::tempdir().unwrap();
        let marker = dir.path().join("ran");
        let tar = package(dir.path(), "new program", &format!("cp DiffCode '{}'\n", marker.display()));
        let exe = dir.path().join("bin/DiffCode");
        install(&tar, &exe, true).unwrap();
        assert_eq!(std::fs::read_to_string(&marker).unwrap(), "new program", "install.sh ran in the unpacked folder");
        // Unpacked again from scratch the next time.
        install(&tar, &exe, true).unwrap();
    }

    #[test]
    fn a_failing_step_says_why() {
        let dir = tempfile::tempdir().unwrap();
        let tar = package(dir.path(), "new program", "echo 'no room' >&2; exit 3");
        let e = install(&tar, &dir.path().join("DiffCode"), true).unwrap_err();
        assert!(e.contains("no room"), "{e}");
        let broken = dir.path().join("downloads/broken.tar.gz");
        std::fs::write(&broken, "not a tarball").unwrap();
        assert!(install(&broken, &dir.path().join("DiffCode"), false).unwrap_err().starts_with("tar"));
    }
}

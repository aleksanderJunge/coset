//! A workspace follows one checkout. A linked worktree has its own HEAD,
//! including when the Coset folder is a subdirectory of the working tree.
use super::{read_checked, Workspace};
use anyhow::{bail, ensure, Context, Result};
use std::fs;
use std::io::ErrorKind;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};

fn line(path: &Path) -> Result<String> {
    let value = String::from_utf8(read_checked(path, false)?)?;
    let value = value.trim_end_matches(['\r', '\n']);
    ensure!(
        !value.is_empty() && !value.contains(['\n', '\r']),
        "Invalid Git metadata"
    );
    Ok(value.to_string())
}

fn directory(root: &Path) -> Result<Option<PathBuf>> {
    for parent in root.ancestors() {
        let marker = parent.join(".git");
        let meta = match fs::symlink_metadata(&marker) {
            Ok(m) => m,
            Err(e) if e.kind() == ErrorKind::NotFound => continue,
            // A user can grant access to one folder without its ancestors.
            Err(e) if e.kind() == ErrorKind::PermissionDenied && parent != root => return Ok(None),
            Err(e) => return Err(e.into()),
        };
        if meta.is_dir() {
            return Ok(Some(marker));
        }
        ensure!(
            meta.is_file(),
            "Cannot use a symlink or special file as .git"
        );
        let description = line(&marker)?;
        let path = description
            .strip_prefix("gitdir: ")
            .context("Invalid Git directory pointer")?;
        let location = parent.join(path).canonicalize()?;
        // Never consult an arbitrary HEAD named in a downloaded .git file.
        // Git records a link in both directions for each linked worktree.
        if location
            .parent()
            .and_then(Path::file_name)
            .is_some_and(|s| s == "worktrees")
        {
            let backlink = line(&location.join("gitdir"))?;
            ensure!(
                location.join(backlink).canonicalize()? == marker,
                "Git worktree link does not match this folder"
            );
        } else {
            // A submodule normally stores its metadata under its parent repository.
            ensure!(parent.ancestors().skip(1).any(|p| location.starts_with(p.join(".git/modules"))),
                "Cannot verify the Git directory for this folder. Use a standard checkout or a linked worktree.");
        }
        return Ok(Some(location));
    }
    Ok(None)
}

impl Workspace {
    pub(super) fn git_head(&self) -> Result<Option<String>> {
        let meta = fs::symlink_metadata(&self.root)?;
        ensure!(
            meta.is_dir() && (meta.dev(), meta.ino()) == self.root_id,
            "Project folder was moved or replaced"
        );
        let Some(git) = directory(&self.root).context("Cannot verify the Git checkout")? else {
            return Ok(None);
        };
        // Git updates files before it moves HEAD. Check both the index and
        // the branch while a scan is in progress, including before publishing.
        for lock in ["index.lock", "HEAD.lock"] {
            match fs::symlink_metadata(git.join(lock)) {
                Err(e) if e.kind() == ErrorKind::NotFound => (),
                Err(e) => return Err(e.into()),
                Ok(_) => bail!("Git is updating the checkout. Coset will retry automatically."),
            }
        }
        let head = line(&git.join("HEAD"))
            .context("Cannot read the Git checkout. Coset will retry automatically.")?;
        Ok(Some(head))
    }

    pub fn check_branch(&self) -> Result<()> {
        ensure!(
            !self.switch_pending()?,
            "A branch switch was interrupted. Finish the switch in Coset before editing."
        );
        let pinned = self.store.get::<String>("branch")?;
        let Some(head) = self.git_head()? else {
            ensure!(
                pinned.is_none(),
                "Git checkout is missing. Restore the original checkout to resume this workspace."
            );
            return Ok(());
        };
        if let Some(stored) = pinned {
            ensure!(
                stored == head,
                "Git checkout changed. Return to {} to resume this workspace.",
                stored.trim_start_matches("ref: refs/heads/")
            );
        } else {
            self.store.set("branch", &head)?;
        }
        Ok(())
    }
}

//! Only a local, explicit branch switch may call this module. Nothing
//! received from the relay schedules Git or chooses a remote.
use super::{file_type, Workspace, MAX_ASSET, TEXT_LIMIT};
use crate::branches::{valid_name, Branch};
use anyhow::{bail, ensure, Context, Result};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

#[derive(Clone, Debug, Serialize, Deserialize)]
pub(super) struct Checkout {
    pub start: String,
    pub end: String,
    initial: String,
    destination: String,
    create: bool,
}

fn command(root: &Path) -> Command {
    let mut cmd = Command::new("/usr/bin/git");
    for (name, _) in std::env::vars_os() {
        if name.as_encoded_bytes().starts_with(b"GIT_") {
            cmd.env_remove(name);
        }
    }
    cmd.current_dir(root)
        .stdin(Stdio::null())
        .env("GIT_OPTIONAL_LOCKS", "0")
        .env("GIT_TERMINAL_PROMPT", "0")
        .env("GIT_NO_LAZY_FETCH", "1")
        .env("LC_ALL", "C")
        .args([
            "--no-pager",
            "--literal-pathspecs",
            "-c",
            "core.fsmonitor=false",
            "-c",
            "core.hooksPath=/dev/null",
            "-c",
            "submodule.recurse=false",
        ]);
    cmd
}

fn run(root: &Path, args: &[&str]) -> Result<Vec<u8>> {
    let out = command(root)
        .args(args)
        .output()
        .context("Git is unavailable on this Mac.")?;
    if !out.status.success() {
        let detail = String::from_utf8_lossy(&out.stderr);
        bail!(
            "Git could not finish the switch. {}",
            detail.trim().chars().take(1000).collect::<String>()
        );
    }
    Ok(out.stdout)
}

fn reference(root: &Path, name: &str) -> Result<Option<String>> {
    let out = command(root)
        .args(["rev-parse", "--verify", "--quiet", name])
        .output()?;
    if out.status.code() == Some(1) {
        return Ok(None);
    }
    let hash = std::str::from_utf8(&out.stdout)?.trim();
    ensure!(
        out.status.success()
            && matches!(hash.len(), 40 | 64)
            && hash.bytes().all(|c| c.is_ascii_hexdigit()),
        "Cannot verify the local Git branch."
    );
    Ok(Some(hash.to_string()))
}

fn tree(root: &Path, hash: &str) -> Result<BTreeMap<String, String>> {
    let data = run(root, &["ls-tree", "-r", "-z", "--full-tree", hash])?;
    let mut files = BTreeMap::new();
    for row in data.split(|b| *b == 0).filter(|r| !r.is_empty()) {
        let Some((info, path)) = std::str::from_utf8(row)?.split_once('\t') else {
            bail!("Invalid path from Git");
        };
        files.insert(path.to_owned(), info.to_owned());
    }
    Ok(files)
}

fn blob(root: &Path, info: Option<&String>, limit: usize) -> Result<Option<Vec<u8>>> {
    let Some(info) = info else { return Ok(None) };
    let hash = info
        .strip_prefix("100644 blob ")
        .or_else(|| info.strip_prefix("100755 blob "))
        .context("A project file on the selected branch is a link or submodule.")?;
    let size: usize = std::str::from_utf8(&run(root, &["cat-file", "-s", hash])?)?
        .trim()
        .parse()?;
    ensure!(size <= limit, "A Git file exceeds Coset’s file size limit.");
    let bytes = run(root, &["cat-file", "blob", hash])?;
    ensure!(bytes.len() == size, "Git returned an incomplete file.");
    Ok(Some(bytes))
}

fn local_name(head: &str) -> Result<&str> {
    head.strip_prefix("ref: refs/heads/")
        .filter(|s| valid_name(s))
        .context("Check out a named Git branch with a supported name before switching in Coset.")
}

fn conflicts(a: &str, b: &str) -> bool {
    let a = a.to_ascii_lowercase();
    let b = b.to_ascii_lowercase();
    a == b || a.starts_with(&format!("{b}/")) || b.starts_with(&format!("{a}/"))
}

impl Checkout {
    pub fn plan(folder: &Workspace, to: &Branch, creating: bool) -> Result<Option<Self>> {
        let root = &folder.root;
        let Some(start) = folder.git_head()? else {
            return Ok(None);
        };
        let current = local_name(&start)?;
        ensure!(root.join(".git").try_exists()?,
            "This project is inside a larger Git checkout. Open the Coset project in its own folder to switch drafts.");
        let git_dir = PathBuf::from(
            std::str::from_utf8(&run(root, &["rev-parse", "--absolute-git-dir"])?)?.trim_end(),
        );
        for marker in [
            "MERGE_HEAD",
            "CHERRY_PICK_HEAD",
            "REVERT_HEAD",
            "rebase-apply",
            "rebase-merge",
            "sequencer",
            "BISECT_LOG",
        ] {
            ensure!(
                !git_dir.join(marker).try_exists()?,
                "Finish the current Git operation before switching branches."
            );
        }
        let mut refs = folder
            .store
            .get::<BTreeMap<String, String>>("live_git_names")?
            .unwrap_or_default();
        refs.insert(folder.store.branch_id().to_owned(), current.to_owned());
        ensure!(refs.contains_key(""), "This folder first opened Git on another live branch. Return to the original Git setup.");
        // Two offline writers can choose the same name. The draft ID remains
        // authoritative. Never point two drafts at the same local Git ref.
        let duplicate = folder
            .store
            .branches()?
            .iter()
            .any(|b| b.id != to.id && b.name.eq_ignore_ascii_case(&to.name));
        let name = if let Some(existing) = refs.get(&to.id) {
            existing.clone()
        } else if duplicate
            || refs
                .values()
                .any(|reference| conflicts(reference, &to.name))
        {
            format!("coset-{}", to.id)
        } else {
            to.name.clone()
        };
        ensure!(
            valid_name(&name)
                && !refs
                    .iter()
                    .any(|(id, reference)| *id != to.id && conflicts(reference, &name)),
            "The local Git branch is already in use by another draft."
        );
        let initial = reference(root, "HEAD")?
            .context("Make the first local Git commit before creating a live branch.")?;
        let end = format!("ref: refs/heads/{name}");
        let target = reference(root, &format!("refs/heads/{name}"))?;
        let create = target.is_none();
        ensure!(
            !create || !to.id.is_empty(),
            "The original local Git branch is missing."
        );
        ensure!(!creating || create || target.as_ref()==Some(&initial),
            "A different local Git branch already uses this name. Choose a new name to fork the live draft.");
        let destination = target.unwrap_or_else(|| initial.clone());
        let plan = Self {
            start,
            end,
            initial,
            destination,
            create,
        };
        plan.verify_index(root)?;
        Ok(Some(plan))
    }

    fn verify_index(&self, root: &Path) -> Result<()> {
        let result = command(root)
            .args([
                "diff",
                "--cached",
                "--quiet",
                "--no-ext-diff",
                "--no-textconv",
                "--",
            ])
            .output()?;
        ensure!(result.status.success(),"Commit or unstage your staged Git changes and resolve any conflicts before switching branches.");
        Ok(())
    }

    pub fn original(&self) -> Result<&str> {
        local_name(&self.start)
    }
    pub fn selected(&self) -> Result<&str> {
        local_name(&self.end)
    }

    /// Only paths whose Git blobs differ need the clean checkout underneath
    /// the live text. Unrelated paths are left to Git's ordinary protections.
    pub fn changes(
        &self,
        folder: &Workspace,
        mut add: impl FnMut(&str, Option<Vec<u8>>, Option<Vec<u8>>) -> Result<()>,
    ) -> Result<()> {
        if self.initial == self.destination {
            return Ok(());
        }
        let before = tree(&folder.root, &self.initial)?;
        let after = tree(&folder.root, &self.destination)?;
        for path in before.keys().chain(after.keys()).collect::<BTreeSet<_>>() {
            if before.get(path) == after.get(path) {
                continue;
            }
            ensure!(path!=".cosetignore", "The local branches have different .cosetignore rules. Match the rules before switching.");
            if !folder.file_is_allowed(path) {
                continue;
            }
            let limit = if file_type(path) == Some(true) {
                MAX_ASSET
            } else {
                TEXT_LIMIT
            };
            add(
                path,
                blob(&folder.root, before.get(path), limit)?,
                blob(&folder.root, after.get(path), limit)?,
            )?;
        }
        Ok(())
    }

    pub fn verify(&self, folder: &Workspace, switched: bool) -> Result<()> {
        let (head, commit) = if switched {
            (&self.end, &self.destination)
        } else {
            (&self.start, &self.initial)
        };
        ensure!(
            folder.git_head()?.as_ref() == Some(head)
                && reference(&folder.root, "HEAD")?.as_ref() == Some(commit),
            "Git moved during the switch. Keep your work and check the local checkout."
        );
        self.verify_index(&folder.root)?;
        Ok(())
    }

    pub fn switch(&self, folder: &Workspace) -> Result<()> {
        self.verify(folder, false)?;
        let name = local_name(&self.end)?;
        let target = reference(&folder.root, &format!("refs/heads/{name}"))?;
        ensure!(
            if self.create {
                target.is_none()
            } else {
                target.as_ref() == Some(&self.destination)
            },
            "The destination Git branch changed. Open the branch list again."
        );
        let mut args = vec![
            "switch",
            "--no-guess",
            "--no-overwrite-ignore",
            "--no-recurse-submodules",
        ];
        if self.create {
            args.extend(["--no-track", "-c"]);
        } else {
            args.push("--");
        }
        args.push(name);
        run(&folder.root, &args)?;
        self.verify(folder, true)
    }
}

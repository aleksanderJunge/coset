//! Bidirectional, ordinary-file projection. Filesystem notifications only
//! schedule scans: correctness never depends on receiving every event.
use crate::store::{Store, ASSET, CHANGE, MAX_ASSET};
use anyhow::{bail, ensure, Context, Result};
use coset_core::paths::{file_type, Policy};
use coset_core::{check_path, digest, path_key, variant, File, Replica, Version};
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs::{self, OpenOptions};
use std::io::{Read, Write};
use std::os::unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use tempfile::NamedTempFile;

const TEXT_LIMIT: usize = 4 * 1024 * 1024;
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
struct Stamp {
    device: u64,
    inode: u64,
    nanoseconds: i64,
    seconds: i64,
    size: u64,
}
impl Stamp {
    fn new(m: &fs::Metadata) -> Self {
        Self {
            device: m.dev(),
            inode: m.ino(),
            nanoseconds: m.ctime_nsec(),
            seconds: m.ctime(),
            size: m.len(),
        }
    }
}
#[derive(Clone, Debug, Serialize, Deserialize)]
struct Base {
    path: String,
    hash: String,
    version: Version,
    stamp: Option<Stamp>,
    asset: bool,
}
#[derive(Clone, Debug)]
struct Seen {
    path: String,
    stamp: Stamp,
    hash: String,
    asset: bool,
}
#[derive(Clone, Debug, Serialize, Deserialize)]
struct Intent {
    id: String,
    next: Base,
    previous: Option<Base>,
}

fn read_policy(root: &Path) -> Result<Policy> {
    let f = root.join(".cosetignore");
    let rules = match fs::symlink_metadata(&f) {
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => String::new(),
        Err(e) => return Err(e.into()),
        Ok(meta) => {
            ensure!(
                meta.is_file() && meta.len() <= 65_536,
                "Use a regular .cosetignore file of at most 64 KiB"
            );
            String::from_utf8(read_checked(&f, false)?)?
        }
    };
    Policy::parse(&rules).context("Check .cosetignore")
}

fn read_checked(path: &Path, asset: bool) -> Result<Vec<u8>> {
    let f = OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK)
        .open(path)?;
    let m = f.metadata()?;
    ensure!(
        m.is_file() && m.nlink() == 1,
        "Expected a regular, unlinked file"
    );
    let limit = if asset { MAX_ASSET } else { TEXT_LIMIT };
    let mut bytes = Vec::new();
    ensure!(
        m.len() <= limit as u64,
        "File exceeds the {} MiB limit",
        limit >> 20
    );
    f.take((limit + 1) as u64).read_to_end(&mut bytes)?;
    ensure!(
        bytes.len() <= limit,
        "File exceeds the {} MiB limit",
        limit >> 20
    );
    if !asset {
        ensure!(
            std::str::from_utf8(&bytes).is_ok() && !bytes.contains(&0),
            "Expected UTF-8 source"
        )
    }
    Ok(bytes)
}
fn read_head(root: &Path) -> Option<String> {
    let git = root.join(".git");
    if !fs::symlink_metadata(&git).is_ok_and(|m| m.is_dir()) {
        return None;
    }
    let head = read_checked(&git.join("HEAD"), false).ok()?;
    Some(String::from_utf8_lossy(&head).trim().to_owned())
}
pub fn mkdir_private(dir: &Path) -> Result<()> {
    fs::create_dir_all(dir)?;
    let m = fs::symlink_metadata(dir)?;
    ensure!(
        m.is_dir() && m.uid() == unsafe { libc::geteuid() },
        "Unsafe private data folder"
    );
    fs::set_permissions(dir, fs::Permissions::from_mode(0o700))?;
    Ok(())
}
fn target(root: &Path, path: &str, create: bool) -> Result<PathBuf> {
    check_path(path)?;
    let mut parent = root.to_path_buf();
    let mut parts = path.split('/').peekable();
    while let Some(p) = parts.next() {
        parent.push(p);
        if parts.peek().is_none() {
            break;
        }
        if create && !parent.try_exists()? {
            fs::create_dir(&parent)?
        }
        let meta = fs::symlink_metadata(&parent)?;
        ensure!(
            meta.is_dir(),
            "Cannot traverse non-directory or symlink: {path}"
        );
    }
    Ok(parent)
}

pub struct Workspace {
    pub root: PathBuf,
    pub home: PathBuf,
    pub store: Store,
    pub doc: Replica,
    projected: BTreeMap<String, Base>,
    root_id: (u64, u64),
    policy: Policy,
    pub warnings: Vec<String>,
}

impl Workspace {
    pub fn open(root: &Path, home: &Path) -> Result<Self> {
        let root = root.canonicalize()?;
        ensure!(
            root.is_dir() && root.parent().is_some(),
            "Select a project folder"
        );
        mkdir_private(home)?;
        ensure!(
            !home.canonicalize()?.starts_with(&root),
            "The service database cannot be inside the project"
        );
        let store = Store::open(home)?;
        if let Some(existing) = store.get::<PathBuf>("root")? {
            ensure!(existing == root, "Wrong replica folder")
        } else {
            store.set("root", &root)?
        }
        let doc = store.load()?;
        let projected = store.get("projection")?.unwrap_or_default();
        let meta = fs::metadata(&root)?;
        let root_id = (meta.dev(), meta.ino());
        if let Some(old) = store.get::<(u64, u64)>("root_id")? {
            ensure!(old==root_id,"Folder identity changed. Choose a new folder to avoid overwriting a different project.");
        } else {
            store.set("root_id", &root_id)?
        }
        let policy = read_policy(&root)?;
        let mut w = Self {
            root,
            home: home.to_owned(),
            store,
            doc,
            projected,
            root_id,
            policy,
            warnings: vec![],
        };
        w.recover_intent()?;
        Ok(w)
    }
    pub fn check_branch(&self) -> Result<()> {
        let meta = fs::symlink_metadata(&self.root)?;
        ensure!(
            meta.is_dir() && (meta.dev(), meta.ino()) == self.root_id,
            "Project folder was moved or replaced"
        );
        if let Some(head) = read_head(&self.root) {
            if let Some(stored) = self.store.get::<String>("branch")? {
                ensure!(
                    stored == head,
                    "Git checkout changed. Return to {} to resume this workspace.",
                    stored.trim_start_matches("ref: refs/heads/")
                );
            } else {
                self.store.set("branch", &head)?;
            }
        }
        Ok(())
    }
    pub fn rules(&self) -> &str {
        &self.policy.rules
    }
    pub fn file_is_allowed(&self, name: &str) -> bool {
        self.policy.allowed(name)
    }
    pub fn ensure_shareable(&self) -> Result<()> {
        for f in self.doc.entries()? {
            ensure!(self.policy.allowed(&f.path),
                "{} is already in local history and now excluded. Copy only the intended files to a fresh folder before sharing.",f.path);
        }
        Ok(())
    }
    pub fn validate(&self) -> Result<()> {
        let files = self.doc.entries()?;
        ensure!(files.len() <= 10_000, "Project exceeds 10,000 files");
        for f in files {
            ensure!(
                !Policy::reserved(&f.path) && file_type(&f.path) == Some(!f.is_text()),
                "Unsupported or mismatched file type: {}",
                f.path
            );
            if f.is_text() && self.doc.length(&f.id)? > TEXT_LIMIT / 3 {
                ensure!(
                    self.doc.text(&f.id)?.len() <= TEXT_LIMIT,
                    "Source file too large: {}",
                    f.path
                )
            }
        }
        Ok(())
    }
    /// Store the accepted bytes exactly once. Rebuild the in-memory copy from
    /// the last durable state if a malformed client or a disk error interrupts it.
    pub fn receive(&mut self, kind: u8, bytes: &[u8], source: Option<&str>) -> Result<bool> {
        if self.store.contains(kind, &digest(bytes))? {
            return Ok(false);
        }
        if kind == ASSET {
            return self.store.append(kind, bytes, source);
        }
        ensure!(kind == CHANGE && !bytes.is_empty(), "Invalid edit");
        let result = (|| -> Result<bool> {
            self.doc.receive(bytes)?;
            self.validate()?;
            self.store.append(kind, bytes, source)
        })();
        if result.is_err() {
            self.doc = self.store.load()?;
        }
        result
    }
    fn recover_intent(&mut self) -> Result<()> {
        if let Some(i) = self.store.get::<Intent>("writing")? {
            let path = target(&self.root, &i.next.path, false)?;
            if path.try_exists()? && digest(&read_checked(&path, i.next.asset)?) == i.next.hash {
                if let Some(old) = i.previous {
                    if path_key(&old.path) != path_key(&i.next.path) {
                        self.retire(&old)?
                    }
                }
                self.projected.insert(i.id, i.next);
                self.store.set("projection", &self.projected)?;
            }
            self.store.delete("writing")?;
        }
        Ok(())
    }

    fn discover(
        &self,
        folder: &Path,
        known: &HashMap<String, &Base>,
        disk: &mut BTreeMap<String, Seen>,
    ) -> Result<()> {
        for item in fs::read_dir(folder)? {
            let item = item?;
            let ty = item.file_type()?;
            let entry = item.path();
            let Some(name) = entry.strip_prefix(&self.root)?.to_str() else {
                continue;
            };
            let path = name.to_owned();
            if self.policy.skip(&path, ty.is_dir()) {
                continue;
            }
            if ty.is_dir() {
                self.discover(&entry, known, disk)?;
                continue;
            }
            let key = path_key(&path);
            if !ty.is_file() {
                let prefix = format!("{key}/");
                if known.contains_key(&key) || known.keys().any(|k| k.starts_with(&prefix)) {
                    bail!("Tracked path is now a link or special file: {path}")
                }
                continue;
            }
            let Some(asset) = file_type(&path) else {
                continue;
            };
            // Ignore common compiler output, even when the user runs LaTeX in-place.
            if path.ends_with(".pdf")
                && entry.with_extension("tex").try_exists()?
                && !known.contains_key(&key)
            {
                continue;
            }
            let meta = item.metadata()?;
            if meta.nlink() != 1 && !known.contains_key(&key) {
                continue;
            }
            let stamp = Stamp::new(&meta);
            let hash =
                if let Some(base) = known.get(&key).filter(|b| b.stamp.as_ref() == Some(&stamp)) {
                    base.hash.clone()
                } else {
                    digest(&read_checked(&entry, asset).with_context(|| {
                        format!("Cannot import {path}. Add it to .cosetignore to skip it.")
                    })?)
                };
            ensure!(
                disk.insert(
                    key,
                    Seen {
                        path: path.clone(),
                        stamp,
                        hash,
                        asset
                    }
                )
                .is_none(),
                "Case-colliding paths: {path}"
            );
            ensure!(disk.len() <= 10000, "Choose a smaller project folder");
        }
        Ok(())
    }
    fn read_seen(&self, s: &Seen) -> Result<Vec<u8>> {
        let data = read_checked(&target(&self.root, &s.path, false)?, s.asset)?;
        ensure!(
            digest(&data) == s.hash,
            "{} changed during scan. Will retry.",
            s.path
        );
        if s.asset {
            self.store.append(ASSET, &data, None)?;
        }
        Ok(data)
    }
    fn absorb(&mut self, id: &str, base: &Base, seen: Option<&Seen>) -> Result<()> {
        if let Some(s) = seen {
            ensure!(s.asset == base.asset, "File type changed: {}", s.path);
        }
        let data = seen
            .filter(|s| s.hash != base.hash)
            .map(|s| self.read_seen(s))
            .transpose()?;
        let (version, bytes) = self.doc.edit_at(&base.version, |external| {
            let Some(s) = seen else {
                return external.remove(id);
            };
            if s.path != base.path {
                external.rename(id, &s.path)?;
            }
            if let Some(data) = data {
                if s.asset {
                    external.update_asset(id, &s.hash)?
                } else {
                    external.update(id, std::str::from_utf8(&data)?)?
                }
            }
            Ok(())
        })?;
        if !bytes.is_empty() {
            self.receive(CHANGE, &bytes, None)?;
        }
        if let Some(s) = seen {
            self.projected.insert(
                id.to_owned(),
                Base {
                    path: s.path.clone(),
                    hash: s.hash.clone(),
                    version,
                    stamp: Some(s.stamp.clone()),
                    asset: s.asset,
                },
            );
        } else {
            self.projected.remove(id);
        }
        self.store.set("projection", &self.projected)?;
        Ok(())
    }
    fn import(&mut self) -> Result<()> {
        let known: HashMap<_, _> = self
            .projected
            .values()
            .map(|b| (path_key(&b.path), b))
            .collect();
        let mut seen = BTreeMap::new();
        self.discover(&self.root, &known, &mut seen)?;
        let mut new: HashSet<_> = seen
            .keys()
            .filter(|k| !known.contains_key(*k))
            .cloned()
            .collect();
        for (id, base) in self.projected.clone() {
            if !self.policy.allowed(&base.path) {
                continue;
            }
            let key = path_key(&base.path);
            let mut observed = seen.remove(&key);
            if observed.is_none() {
                let matches: Vec<_> = new
                    .iter()
                    .filter(|k| {
                        let s = &seen[*k];
                        s.asset == base.asset
                            && (s.hash == base.hash
                                || base.stamp.as_ref().is_some_and(|b| {
                                    b.device == s.stamp.device && b.inode == s.stamp.inode
                                }))
                    })
                    .cloned()
                    .collect();
                if matches.len() == 1 {
                    new.remove(&matches[0]);
                    observed = seen.remove(&matches[0]);
                }
            }
            if observed
                .as_ref()
                .is_none_or(|s| s.hash != base.hash || s.path != base.path)
            {
                self.absorb(&id, &base, observed.as_ref())
                    .with_context(|| format!("Could not import {}", base.path))?;
            } else if let Some(s) = observed {
                self.projected.get_mut(&id).unwrap().stamp = Some(s.stamp);
            }
        }
        if seen.is_empty() {
            return Ok(());
        }
        let mut changes = self.doc.fork();
        let version = changes.version();
        let existing: HashMap<_, _> = changes
            .entries()?
            .into_iter()
            .map(|f| (path_key(&f.path), f))
            .collect();
        let mut bases = vec![];
        for (key, s) in seen {
            if !new.contains(&key) {
                continue;
            }
            let data = self.read_seen(&s)?;
            let id = if let Some(f) = existing.get(&key) {
                let equal = if let Some(hash) = &f.blob {
                    hash == &s.hash
                } else {
                    digest(changes.text(&f.id)?.as_bytes()) == s.hash
                };
                if !equal {
                    let alt = variant(&s.path, &format!("local {}", &s.hash[..8]));
                    self.backup(&s.path, &data)?;
                    if s.asset {
                        changes.new_asset(&alt, &s.hash)?
                    } else {
                        changes.new_text(&alt, std::str::from_utf8(&data)?)?
                    }
                } else {
                    f.id.clone()
                }
            } else if s.asset {
                changes.new_asset(&s.path, &s.hash)?
            } else {
                changes.new_text(&s.path, std::str::from_utf8(&data)?)?
            };
            bases.push((id, s));
        }
        let bytes = changes.delta(&version)?;
        if !bytes.is_empty() {
            self.receive(CHANGE, &bytes, None)?;
        }
        let latest = self.doc.version();
        for (id, s) in bases {
            self.projected.insert(
                id,
                Base {
                    path: s.path,
                    hash: s.hash,
                    version: latest.clone(),
                    stamp: Some(s.stamp),
                    asset: s.asset,
                },
            );
        }
        self.store.set("projection", &self.projected)?;
        Ok(())
    }
    fn backup(&self, path: &str, bytes: &[u8]) -> Result<()> {
        let root = self.home.join("Recovered");
        mkdir_private(&root)?;
        let name = Path::new(path)
            .file_name()
            .context("Missing file name")?
            .to_string_lossy();
        let dest = root.join(format!("{}-{}", &digest(bytes)[..12], name));
        if !dest.exists() {
            fs::write(dest, bytes)?;
        }
        Ok(())
    }
    fn retire(&self, base: &Base) -> Result<()> {
        let full = self.root.join(&base.path);
        if !full.try_exists()? {
            return Ok(());
        }
        let full = target(&self.root, &base.path, false)?;
        let data = read_checked(&full, base.asset)?;
        ensure!(
            digest(&data) == base.hash,
            "{} changed before removal, rescan needed",
            base.path
        );
        self.backup(&base.path, &data)?;
        let m = fs::symlink_metadata(&full)?;
        if base.stamp.as_ref().is_some_and(|s| *s != Stamp::new(&m)) {
            ensure!(
                digest(&read_checked(&full, base.asset)?) == base.hash,
                "File changed while retiring"
            );
        }
        fs::remove_file(full)?;
        Ok(())
    }
    fn write_file(
        &mut self,
        f: &File,
        bytes: &[u8],
        mut base: Base,
        prev: Option<Base>,
    ) -> Result<Base> {
        let path = target(&self.root, &f.path, true)?;
        let mut tmp = NamedTempFile::new_in(path.parent().unwrap())?;
        tmp.write_all(bytes)?;
        tmp.as_file_mut().sync_data()?;
        self.store.set(
            "writing",
            &Intent {
                id: f.id.clone(),
                next: base.clone(),
                previous: prev.clone(),
            },
        )?;
        if let Some(old) = prev
            .as_ref()
            .filter(|old| path_key(&old.path) == path_key(&f.path))
        {
            let previous = read_checked(&path, old.asset)?;
            ensure!(
                digest(&previous) == old.hash,
                "{} changed before save. Retrying.",
                f.path
            );
            let mode = fs::symlink_metadata(&path)?.permissions().mode() & 0o777;
            tmp.as_file_mut()
                .set_permissions(fs::Permissions::from_mode(mode))?;
            tmp.persist(&path)?;
        } else {
            tmp.persist_noclobber(&path)
                .with_context(|| format!("Will not overwrite an existing {}", f.path))?;
            if let Some(old) = &prev {
                self.retire(old)?
            }
        }
        base.stamp = Some(Stamp::new(&fs::metadata(path)?));
        self.projected.insert(f.id.clone(), base.clone());
        self.store.set("projection", &self.projected)?;
        self.store.delete("writing")?;
        Ok(base)
    }
    fn project(&mut self) -> Result<()> {
        let files = self.doc.entries()?;
        let version = self.doc.version();
        let mut destinations = HashMap::new();
        for f in &files {
            destinations.insert(path_key(&f.path), f.id.as_str());
            for (end, _) in f.path.match_indices('/') {
                destinations.insert(path_key(&f.path[..end]), "");
            }
        }
        let ids: HashSet<_> = files.iter().map(|f| f.id.as_str()).collect();
        for (id, base) in self.projected.clone() {
            // A concurrent add can displace an existing file into a conflict
            // copy. Free all reassigned names before creating any winners.
            let reassigned = destinations
                .get(&path_key(&base.path))
                .is_some_and(|s| *s != id);
            if (reassigned || !ids.contains(id.as_str())) && self.policy.allowed(&base.path) {
                self.retire(&base)?;
                self.projected.remove(&id);
                self.store.set("projection", &self.projected)?;
            }
        }
        for f in files {
            if !self.policy.allowed(&f.path) {
                self.warnings.push(format!(
                    "{} is ignored on this Mac but remains in recorded history.",
                    f.path
                ));
                continue;
            }
            let prior = self
                .projected
                .get(&f.id)
                .filter(|b| self.policy.allowed(&b.path))
                .cloned();
            if f.conflicted {
                for h in &f.alternatives {
                    if let Some(bytes) = self.store.asset(h)? {
                        self.backup(&f.path, &bytes)?
                    }
                }
                self.warnings
                    .push(format!("Review conflicting edits in {}", f.path));
            }
            if prior
                .as_ref()
                .is_some_and(|b| b.path == f.path && b.version == version)
            {
                continue;
            }
            let data = if let Some(hash) = &f.blob {
                if prior
                    .as_ref()
                    .is_some_and(|b| b.path == f.path && b.hash == *hash)
                {
                    continue;
                }
                let Some(data) = self.store.asset(hash)? else {
                    self.warnings.push(format!("Waiting for {}", f.path));
                    continue;
                };
                data
            } else {
                self.doc.text(&f.id)?.into_bytes()
            };
            let hash = digest(&data);
            if prior
                .as_ref()
                .is_some_and(|b| b.path == f.path && b.hash == hash)
            {
                // The projected bytes still describe the earlier causal base.
                continue;
            }
            let base = Base {
                path: f.path.clone(),
                hash,
                version: version.clone(),
                stamp: None,
                asset: f.blob.is_some(),
            };
            self.write_file(&f, &data, base, prior)?;
        }
        Ok(())
    }
    pub fn reconcile(&mut self) -> Result<()> {
        self.check_branch()?;
        self.policy = read_policy(&self.root)?;
        self.warnings.clear();
        self.recover_intent()?;
        self.import()?;
        self.project()?;
        Ok(())
    }
}

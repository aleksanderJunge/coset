use anyhow::Result;
use coset::disk::Workspace;
use coset::store::CHANGE;
use coset_core::{digest, Replica};
use std::fs;
use std::os::unix::fs::symlink;
use tempfile::tempdir;

fn sync(a: &Workspace, b: &mut Workspace) -> Result<()> {
    let mut at = 0;
    while let Some(record) = a.store.next(at, "")? {
        b.receive(record.kind, &record.bytes, None)?;
        at = record.seq;
    }
    b.reconcile()
}
#[test]
fn crash_replay_and_external_save_on_stale_file() -> Result<()> {
    let root = tempdir()?;
    let db = tempdir()?;
    let file = root.path().join("main.tex");
    fs::write(&file, "A green field.")?;
    let mut w = Workspace::open(root.path(), db.path())?;
    w.reconcile()?;
    let mut other = Replica::load(&w.doc.snapshot())?;
    let id = other.entries()?[0].id.clone();
    let base = other.version();
    other.splice(&id, 2, 0, "bright ")?;
    w.receive(CHANGE, &other.delta(&base)?, None)?;
    drop(w); // committed to SQLite, still waiting for projection
    fs::write(&file, "A green field nearby.")?;
    let mut w = Workspace::open(root.path(), db.path())?;
    w.reconcile()?;
    assert_eq!(fs::read_to_string(&file)?, "A bright green field nearby.");
    w.store.checkpoint(&mut w.doc)?;
    let count = w.store.latest()?;
    drop(w);
    let mut w = Workspace::open(root.path(), db.path())?;
    for _ in 0..4 {
        w.reconcile()?
    }
    assert_eq!(w.store.latest()?, count);
    assert_eq!(w.doc.text(&id)?, "A bright green field nearby.");
    Ok(())
}
#[test]
fn two_folders_binary_rename_delete_offline_and_recovery() -> Result<()> {
    let dirs = [tempdir()?, tempdir()?, tempdir()?, tempdir()?];
    let (a, b) = (dirs[0].path(), dirs[1].path());
    fs::write(a.join("main.tex"), "Text")?;
    fs::write(a.join("plot.png"), [0, 255, 1, 2])?;
    fs::write(a.join("main.pdf"), "generated pdf")?;
    fs::write(a.join("skip.txt"), "unshared")?;
    fs::write(a.join(".cosetignore"), "skip.txt\n*.py")?;
    let mut alice = Workspace::open(a, dirs[2].path())?;
    let mut bob = Workspace::open(b, dirs[3].path())?;
    alice.reconcile()?;
    sync(&alice, &mut bob)?;
    assert_eq!(fs::read(b.join("plot.png"))?, vec![0, 255, 1, 2]);
    assert!(!b.join("main.pdf").exists() && !b.join("skip.txt").exists());
    fs::write(a.join("main.tex"), "One Text")?;
    fs::rename(b.join("main.tex"), b.join("new.tex"))?;
    bob.reconcile()?;
    fs::write(b.join("new.tex"), "Text Two")?;
    alice.reconcile()?;
    bob.reconcile()?;
    sync(&bob, &mut alice)?;
    sync(&alice, &mut bob)?;
    for folder in [a, b] {
        assert_eq!(fs::read_to_string(folder.join("new.tex"))?, "One Text Two");
        assert!(!folder.join("main.tex").exists());
    }
    fs::remove_file(b.join("plot.png"))?;
    bob.reconcile()?;
    sync(&bob, &mut alice)?;
    assert!(!a.join("plot.png").exists());
    assert_eq!(fs::read_dir(dirs[2].path().join("Recovered"))?.count(), 2);
    Ok(())
}
#[test]
fn unsafe_links_and_checkout_are_never_followed() -> Result<()> {
    let dir = tempdir()?;
    let other = tempdir()?;
    let root = dir.path();
    fs::create_dir(root.join(".git"))?;
    fs::write(root.join(".git/HEAD"), "ref: refs/heads/main\n")?;
    symlink(other.path(), root.join("evil"))?;
    let db = tempdir()?;
    let mut w = Workspace::open(root, db.path())?;
    w.reconcile()?;
    let mut edit = Replica::new();
    edit.new_text("evil/danger.tex", "Example")?;
    w.receive(CHANGE, &edit.snapshot(), None)?;
    assert!(w.reconcile().is_err());
    assert!(!other.path().join("danger.tex").exists());
    fs::write(root.join(".git/HEAD"), "ref: refs/heads/topic\n")?;
    assert!(w.check_branch().is_err());
    Ok(())
}
#[test]
fn asset_conflict_recovers_alternative() -> Result<()> {
    let dirs = [tempdir()?, tempdir()?, tempdir()?, tempdir()?];
    let mut a = Workspace::open(dirs[0].path(), dirs[1].path())?;
    let mut b = Workspace::open(dirs[2].path(), dirs[3].path())?;
    fs::write(a.root.join("plot.pdf"), "Original")?;
    a.reconcile()?;
    sync(&a, &mut b)?;
    fs::write(a.root.join("plot.pdf"), "Left")?;
    fs::write(b.root.join("plot.pdf"), "Right")?;
    a.reconcile()?;
    b.reconcile()?;
    sync(&a, &mut b)?;
    sync(&b, &mut a)?;
    let winner = fs::read(a.root.join("plot.pdf"))?;
    assert_eq!(winner, fs::read(b.root.join("plot.pdf"))?);
    let other = if winner == b"Left" {
        b"Right".as_slice()
    } else {
        b"Left".as_slice()
    };
    for w in [a, b] {
        assert_eq!(
            other,
            fs::read(
                w.home
                    .join("Recovered")
                    .join(format!("{}-plot.pdf", &digest(other)[..12]))
            )?
        );
    }
    Ok(())
}

#[test]
fn concurrent_same_name_additions_preserve_both_on_both_disks() -> Result<()> {
    let dirs = [tempdir()?, tempdir()?, tempdir()?, tempdir()?];
    let mut a = Workspace::open(dirs[0].path(), dirs[1].path())?;
    let mut b = Workspace::open(dirs[2].path(), dirs[3].path())?;
    for (w, word) in [(&mut a, "first writer"), (&mut b, "second writer")] {
        fs::write(w.root.join("main.tex"), word)?;
        w.reconcile()?;
    }
    sync(&a, &mut b)?;
    sync(&b, &mut a)?;
    assert_eq!(a.doc.entries()?, b.doc.entries()?);
    for w in [&mut a, &mut b] {
        let at = w.store.latest()?;
        w.reconcile()?;
        assert_eq!(
            w.store.latest()?,
            at,
            "moving a conflict must not generate edits"
        );
        let mut versions = vec![];
        for f in w.doc.entries()? {
            let bytes = fs::read_to_string(w.root.join(&f.path))?;
            assert_eq!(bytes, w.doc.text(&f.id)?);
            versions.push(bytes)
        }
        versions.sort();
        assert_eq!(versions, ["first writer", "second writer"]);
    }
    Ok(())
}

#[test]
fn directory_collides_with_a_file_and_tracked_parent_becomes_link() -> Result<()> {
    let dirs = [tempdir()?, tempdir()?, tempdir()?, tempdir()?, tempdir()?];
    let mut a = Workspace::open(dirs[0].path(), dirs[1].path())?;
    let mut b = Workspace::open(dirs[2].path(), dirs[3].path())?;
    let folder = b.root.join("caption.tex");
    fs::write(a.root.join("caption.tex"), "file")?;
    fs::create_dir(&folder)?;
    fs::write(folder.join("body.tex"), "in folder")?;
    a.reconcile()?;
    b.reconcile()?;
    sync(&a, &mut b)?;
    sync(&b, &mut a)?;
    assert_eq!(a.doc.entries()?, b.doc.entries()?);
    for w in [&mut a, &mut b] {
        assert_eq!(
            fs::read_to_string(w.root.join("caption.tex/body.tex"))?,
            "in folder"
        );
        assert_eq!(w.doc.entries()?.len(), 2);
    }
    let at = b.store.latest()?;
    fs::rename(&folder, b.root.join(".moved"))?;
    symlink(dirs[4].path(), &folder)?;
    assert!(b.reconcile().is_err());
    assert_eq!(b.store.latest()?, at);
    assert_eq!(b.doc.entries()?.len(), 2);
    Ok(())
}

#[test]
fn changing_ignore_does_not_break_other_edits_or_send_private_changes() -> Result<()> {
    let dir = tempdir()?;
    let db = tempdir()?;
    let root = dir.path();
    let mut w = Workspace::open(root, db.path())?;
    fs::write(root.join("private.tex"), "old")?;
    fs::write(root.join("paper.tex"), "draft")?;
    w.reconcile()?;
    fs::write(root.join(".cosetignore"), "private.tex\nsecrets/\n*.xyz\n")?;
    fs::write(root.join("private.tex"), "private changes")?;
    fs::write(root.join("paper.tex"), "updated")?;
    w.reconcile()?;
    assert!(w.ensure_shareable().is_err());
    for f in w.doc.entries()? {
        let text = w.doc.text(&f.id)?;
        if f.path == "paper.tex" {
            assert_eq!(text, "updated")
        } else {
            assert_eq!(text, "old")
        }
    }
    assert_eq!(
        fs::read_to_string(root.join("private.tex"))?,
        "private changes"
    );
    Ok(())
}

use super::*;
use serde_json::json;

#[test]
fn offline_convergence_with_rename_and_cursor() -> Result<()> {
    let mut a = Replica::new();
    let id = a.new_text("sections/test.tex", "The result is significant.")?;
    let shared = a.version();
    let mut b = Replica::load(&a.snapshot())?;
    let cursor = b.mark(&id, 14)?;
    a.splice(&id, 4, 0, "experimental ")?;
    b.splice(&id, 14, 0, "statistically ")?;
    b.rename(&id, "sections/evaluation.tex")?;
    let da = a.delta(&shared)?;
    let db = b.delta(&shared)?;
    a.receive(&db)?;
    b.receive(&da)?;
    b.receive(&da)?;
    assert_eq!(
        a.text(&id)?,
        "The experimental result is statistically significant."
    );
    assert_eq!(a.text(&id)?, b.text(&id)?);
    assert_eq!(&a.text(&id)?[a.resolve(&id, &cursor)?..], "significant.");
    assert_eq!(a.version(), b.version());
    assert_eq!(a.entries()?[0].path, "sections/evaluation.tex");
    Ok(())
}
#[test]
fn utf16_positions_and_head_tracking() -> Result<()> {
    let mut a = Replica::new();
    let id = a.new_text("doc.tex", "Ω🌷abc")?;
    assert_eq!(a.length(&id)?, 6);
    let at_b = a.mark(&id, 4)?;
    let mut b = Replica::load(&a.snapshot())?;
    let delta = editor::handle(
        &mut a,
        &json!({"op":"edit","id":id,"start":1,"delete":2,"text":"✧"}),
    )?;
    b.receive(&decode(delta["data"].as_str().unwrap())?)?;
    assert_eq!(b.text(&id)?, "Ω✧abc");
    assert_eq!(b.resolve(&id, &at_b)?, 3);
    assert!(a.splice(&id, 42, 0, "?").is_err());
    Ok(())
}
#[test]
fn external_file_has_its_own_base() -> Result<()> {
    let mut a = Replica::new();
    let id = a.new_text("a.tex", "North and south")?;
    let base = a.version();
    a.splice(&id, 5, 0, " pole")?;
    let (_, bytes) = a.edit_at(&base, |file| file.update(&id, "North and south pole"))?;
    a.receive(&bytes)?;
    assert_eq!(a.text(&id)?, "North pole and south pole");
    Ok(())
}
#[test]
fn simultaneous_creates_and_delete_vs_edit() -> Result<()> {
    let mut a = Replica::new();
    let id = a.new_text("main.tex", "A")?;
    let mut b = Replica::load(&a.snapshot())?;
    a.new_text("café.tex", "foo")?;
    b.new_text("CAFE\u{301}.TEX", "bar")?;
    a.remove(&id)?;
    b.splice(&id, 1, 0, "B")?;
    a.merge(&mut b)?;
    b.merge(&mut a)?;
    let files = a.entries()?;
    assert_eq!(files.len(), 3);
    assert_eq!(files, b.entries()?);
    assert!(files.iter().any(|f| f.path.contains("copy ")));
    assert_eq!(a.text(&id)?, "AB");
    assert!(files.iter().find(|f| f.id == id).unwrap().conflicted);
    Ok(())
}
#[test]
fn asset_conflict_keeps_both() -> Result<()> {
    let mut a = Replica::new();
    let id = a.new_asset("plot.pdf", &digest(b"start"))?;
    let mut b = Replica::load(&a.snapshot())?;
    a.update_asset(&id, &digest(b"left"))?;
    b.update_asset(&id, &digest(b"right"))?;
    a.merge(&mut b)?;
    let f = a.entries()?.remove(0);
    assert!(f.conflicted);
    assert_eq!(f.alternatives.len(), 1);
    Ok(())
}
#[test]
fn project_paths_are_relative() {
    for p in [
        "", "a/.git/x", "/abs", "a/b/..", "a/../b", "x\\y", "a//b", "./foo", "file:ads", "a/\0",
    ] {
        assert!(check_path(p).is_err(), "{p:?}");
    }
}
#[test]
fn end_anchors_track_terminal_unicode() -> Result<()> {
    let mut a = Replica::new();
    let id = a.new_text("music.tex", "Hello 🎶")?;
    let start = a.mark(&id, 6)?;
    let end = a.mark(&id, 8)?;
    a.splice(&id, 0, 0, "First. ")?;
    assert_eq!(a.resolve(&id, &start)?, 13);
    assert_eq!(a.resolve(&id, &end)?, 15);
    Ok(())
}

#[test]
fn disk_edit_carries_only_its_own_changes() -> Result<()> {
    let mut origin = Replica::new();
    let id = origin.new_text("proof.tex", "A result.\nProof.\n")?;
    let heading = origin.new_text("intro.tex", "Introduction")?;
    let initial = origin.snapshot();
    let base = origin.version();
    let mut later = Replica::load(&initial)?;
    later.splice(&id, 15, 0, " by induction")?;
    later.update(&heading, "Introduction and notation")?;
    let peer = later.delta(&base)?;
    origin.receive(&peer)?;
    let now = origin.version();
    let (unchanged, empty) =
        origin.edit_at(&base, |file| file.update(&id, "A result.\nProof.\n"))?;
    assert_eq!(unchanged, base);
    assert!(empty.is_empty());
    let (disk_heads, bytes) = origin.edit_at(&base, |file| {
        assert_eq!(file.text(&id)?, "A result.\nProof.\n");
        assert_eq!(file.text(&heading)?, "Introduction");
        file.update(&id, "The result.\nProof.\n")
    })?;
    assert_eq!(origin.version(), now);
    // A peer that hasn't seen the other change must see *only* the disk edit.
    let mut reader = Replica::load(&initial)?;
    reader.receive(&bytes)?;
    assert!(!reader.missing_dependencies());
    assert_eq!(reader.version(), disk_heads);
    assert_eq!(reader.text(&id)?, "The result.\nProof.\n");
    assert_eq!(reader.text(&heading)?, "Introduction");
    reader.receive(&peer)?;
    origin.receive(&bytes)?;
    assert_eq!(reader.version(), origin.version());
    assert_eq!(reader.text(&id)?, "The result.\nProof by induction.\n");
    assert_eq!(reader.text(&heading)?, "Introduction and notation");
    let concurrent = reader.version();
    assert_eq!(concurrent.len(), 2);
    reader.splice(&id, 0, 0, "§ ")?;
    let (_, second) = reader.edit_at(&concurrent, |file| {
        file.update(&id, "The result.\nProof by induction on n.\n")
    })?;
    reader.receive(&second)?;
    assert_eq!(
        reader.text(&id)?,
        "§ The result.\nProof by induction on n.\n"
    );
    Ok(())
}

#[test]
fn unknown_disk_heads_are_rejected_before_editing() -> Result<()> {
    let mut doc = Replica::new();
    doc.new_text("paper.tex", "Keep this")?;
    let before = doc.version();
    for invalid in [vec!["00".repeat(32)], vec!["bogus".to_owned()]] {
        assert!(doc
            .edit_at(&invalid, |_| panic!("used an unknown base"))
            .is_err());
    }
    assert_eq!(doc.version(), before);
    Ok(())
}

#[test]
fn surrounded_text_retains_ids_and_concurrent_writing() -> Result<()> {
    let mut local = Replica::new();
    let id = local.new_text("proof.tex", "A 🧩 lemma.")?;
    let base = local.version();
    let anchored = local.mark(&id, 5)?;
    let mut peer = Replica::load(&local.snapshot())?;
    peer.splice(&id, 5, 0, "short ")?;
    let result = editor::handle(
        &mut local,
        &json!({
            "op":"batchEdit", "id":id, "edits":[
                {"start":2,"delete":0,"text":"\\emph{"},
                {"start":10,"delete":0,"text":"}"}
            ]
        }),
    )?;
    let delta = decode(result["data"].as_str().unwrap())?;
    assert_eq!(local.text(&id)?, "A \\emph{🧩 lemma}.");
    assert_eq!(local.doc.get_changes(&Replica::hashes(&base)?).len(), 1);
    let incoming = peer.delta(&base)?;
    peer.receive(&delta)?;
    local.receive(&incoming)?;
    assert_eq!(peer.text(&id)?, "A \\emph{🧩 short lemma}.");
    assert_eq!(peer.version(), local.version());
    assert_eq!(peer.resolve(&id, &anchored)?, 17);
    Ok(())
}

#[test]
fn invalid_batches_cannot_apply_one_side_of_a_pair() -> Result<()> {
    let mut doc = Replica::new();
    let id = doc.new_text("fragment.tex", "🌱abc")?;
    let base = doc.version();
    for ranges in [
        vec![(0, 0, "("), (1, 0, ")")],
        vec![(0, 0, "("), (6, 0, ")")],
        vec![(0, 3, "("), (2, 0, ")")],
        vec![(0, 0, "("), (5, usize::MAX, ")")],
        vec![(0, 0, "("), (5, 0, "\0")],
    ] {
        assert!(doc.splice_many(&id, &ranges).is_err());
        assert_eq!(doc.version(), base);
        assert_eq!(doc.text(&id)?, "🌱abc");
    }
    Ok(())
}

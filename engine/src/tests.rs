use super::*;
use serde_json::json;

#[test]
fn writer_survives_transfer_and_forks_without_reusing_an_actor() -> Result<()> {
    use authorship::Authorship;
    let mut a = Replica::new();
    assert_eq!(a.writer(), None);
    for bad in [
        "",
        "aa",
        "Alice",
        "1writer",
        "user name",
        "x\nx",
        "@user",
        "abcdefghijklmnopqrstuvwxyz",
    ] {
        assert!(a.set_writer(Some(bad)).is_err());
    }
    a.set_writer(Some("test_writer2"))?;
    let id = a.new_text("proof.tex", "A result.")?;
    let base = a.version();
    let raw = a.delta(&vec![])?;
    let first = Authorship::read(&raw, &base).unwrap();
    assert_eq!(first.username.as_deref(), Some("test_writer2"));
    let mut b = Replica::load(&a.snapshot())?;
    assert_eq!(b.writer(), None);
    let mut c = a.fork();
    assert_eq!(c.writer(), a.writer());
    a.set_writer(Some("test_writer2"))?;
    a.splice(&id, 0, 0, "One. ")?;
    c.splice(&id, 9, 0, " Two.")?;
    let edit = a.delta(&base)?;
    let other = c.delta(&base)?;
    assert!(Authorship::read(&edit, &base).is_none());
    assert_eq!(
        Authorship::read(&edit, &a.version()).unwrap().session,
        first.session
    );
    let fork = Authorship::read(&other, &c.version()).unwrap();
    assert_eq!(fork.username, first.username);
    assert_ne!(fork.session, first.session);
    b.receive(&edit)?;
    b.receive(&other)?;
    assert_eq!(b.text(&id)?, "One. A result. Two.");
    assert_eq!(b.writer(), None);
    assert!(Authorship::read(&b.delta(&vec![])?, &b.version()).is_none());
    let both = b.version();
    b.splice(&id, 0, 0, "Legacy ")?;
    let legacy = Authorship::read(&b.delta(&both)?, &b.version()).unwrap();
    assert_eq!(legacy.username, None);
    b.set_writer(Some("bob"))?;
    let (version, import) = b.edit_at(&base, |file| file.update(&id, "A long result."))?;
    assert_eq!(
        Authorship::read(&import, &version)
            .unwrap()
            .username
            .as_deref(),
        Some("bob")
    );
    b.set_writer(None)?;
    assert_eq!(b.writer(), None);
    Ok(())
}

#[test]
fn attribution_uses_surviving_text_even_on_identical_lines() -> Result<()> {
    let mut a = Replica::new();
    let mut changes = std::collections::HashMap::new();
    let mut add = |doc: &mut Replica, index| {
        let hash = Replica::hashes(&doc.version()).unwrap()[0].0;
        changes.insert(hash, index);
    };
    a.set_writer(Some("alice"))?;
    let id = a.new_text("a.tex", "Ω🌷\nΩ🌷\n\n")?;
    add(&mut a, 1);
    a.set_writer(Some("bob"))?;
    a.splice(&id, 4, 0, "Ω🌷\n")?;
    add(&mut a, 2);
    a.splice(&id, 9, 0, " plus ")?;
    add(&mut a, 3);
    a.splice(&id, 0, 0, "  ")?;
    add(&mut a, 4);
    a.rename(&id, "b.tex")?;
    add(&mut a, 5);
    assert_eq!(a.text(&id)?, "  Ω🌷\nΩ🌷\nΩ plus 🌷\n\n");
    let expected = vec![vec![1], vec![2], vec![3, 1], vec![1], vec![0]];
    assert_eq!(a.line_sources(&id, &changes)?, expected);
    let mut b = Replica::load(&a.snapshot())?;
    assert_eq!(b.line_sources(&id, &changes)?, expected);
    b.splice(&id, 11, 6, "")?;
    assert_eq!(b.line_sources(&id, &changes)?[2], vec![1]);
    assert_eq!(b.line_sources(&id, &Default::default())?, vec![vec![0]; 5]);
    Ok(())
}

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

#[test]
fn historical_heads_match_individual_replay() -> Result<()> {
    let mut a = Replica::new();
    let mut events = Vec::new();
    let empty = a.version();
    let other = a.new_text("notes.tex", "A different file")?;
    events.push(a.delta(&empty)?);
    let start = a.version();
    let id = a.new_text("paper.tex", "Lemma 🌱\n")?;
    events.push(a.delta(&start)?);
    let shared = a.version();
    let mut b = a.fork();
    a.splice(&id, 0, 0, "The ")?;
    b.splice(&id, b.length(&id)?, 0, "Proof.\n")?;
    let peer = b.delta(&shared)?;
    events.push(a.delta(&shared)?);
    events.push(peer.clone());
    a.receive(&peer)?;
    let merged = a.version();
    a.rename(&id, "part.tex")?;
    events.push(a.delta(&merged)?);
    let prior = a.version();
    a.splice(&other, 0, 1, "The")?;
    let _mid = a.version();
    a.splice(&id, 0, 3, "This")?;
    events.push(a.delta(&prior)?); // Multiple changes in one record.
    events.push(peer); // Duplicate.
    let before = a.version();
    a.splice(&id, 0, 0, "§")?;
    let first = a.delta(&before)?;
    let after = a.version();
    a.splice(&id, 1, 0, "§")?;
    events.push(a.delta(&after)?); // Arrives before its dependency.
    events.push(first);
    events.push(a.snapshot());
    let last = a.version();
    let mut concurrent = a.fork();
    a.remove(&id)?;
    concurrent.splice(&id, 0, 0, "Survives deletion ")?;
    events.push(a.delta(&last)?);
    events.push(concurrent.delta(&last)?);

    for n in [1, 3, events.len()] {
        let mut reader = Replica::new();
        let mut ordinary = Replica::new();
        for group in events.chunks(n) {
            let points = reader.receive_history(&id, group)?;
            assert_eq!(points.len(), group.len());
            for (event, point) in group.iter().zip(points) {
                ordinary.receive(event)?;
                assert_eq!(point.heads, ordinary.version());
                let file = ordinary.entries()?.into_iter().find(|f| f.id == id);
                assert_eq!(point.marker, file.map(|f| (f.path, f.revision)));
                if point.marker.is_some() {
                    assert_eq!(reader.text_at(&id, &point.heads)?, ordinary.text(&id)?);
                }
            }
        }
        assert!(!reader.missing_dependencies());
    }
    Ok(())
}

#[test]
fn encrypted_markers_pin_exact_project_heads_and_never_edit_a_file() -> Result<()> {
    use crate::history::Activity;
    let mut origin = Replica::new();
    let mut frames = vec![];
    let intro = origin.new_text("notes.tex", "A lemma.\n")?;
    let image = origin.new_asset("diagram.png", &digest(b"original"))?;
    let initial = origin.entries()?;
    frames.push(origin.delta(&vec![])?);
    let version = origin.version();
    let mut peer = origin.fork();
    peer.rename(&intro, "part.tex")?;
    peer.update_asset(&image, &digest(b"revised"))?;
    peer.mark_external();
    let remote = peer.delta(&version)?;
    origin.splice(&intro, 0, 0, "One. ")?;
    frames.push(origin.delta(&version)?);
    origin.receive(&remote)?;
    frames.push(remote);
    let both = origin.version();
    assert_eq!(both.len(), 2);
    let saved = origin.entries()?;
    origin.remove(&intro)?;
    frames.push(origin.delta(&both)?);
    let live = origin.version();
    for invalid in ["", "  ", "Line\nbreak", &"G".repeat(81)] {
        assert!(origin.bookmark(both.clone(), invalid).is_err());
    }
    assert!(origin.bookmark(vec!["00".repeat(32)], "Invalid").is_err());
    let label = origin.bookmark(both.clone(), "Draft ∑")?;
    assert!(!label.is_empty());
    assert_eq!(origin.version(), live);
    origin.receive(&label)?;
    frames.push(label);
    let mut read = Replica::new();
    let points = read.receive_project_history(&frames)?;
    assert_eq!(points[2].1, Activity::External);
    let Activity::Named(bookmark) = &points[4].1 else {
        panic!("Missing named version")
    };
    assert_eq!(bookmark.title, "Draft ∑");
    assert_eq!(bookmark.version, both);
    assert_eq!(read.entries_at(&both)?, saved);
    assert_eq!(read.entries_at(&version)?, initial);
    assert_eq!(read.text_at(&intro, &both)?, "One. A lemma.\n");
    assert_eq!(read.entries()?, origin.entries()?);
    assert_eq!(read.entries()?.len(), 1);
    let mut from_disk = Replica::load(&origin.snapshot())?;
    assert_eq!(from_disk.version(), read.version());
    let mut cold = Replica::new();
    cold.receive_project_history(&frames[..4])?;
    let delta = from_disk.delta(&live)?;
    let loaded = cold.receive_project_history(&[delta])?;
    assert_eq!(loaded[0].1, points[4].1);
    Ok(())
}

#[test]
fn paired_reference_is_one_change_or_none() -> Result<()> {
    let mut r = Replica::new();
    let a = r.new_text("main.tex", "See \\ref{Given an")?;
    let b = r.new_text(
        "lemma.tex",
        "🌿\n\\begin{lemma}\nGiven an object…\n\\end{lemma}",
    )?;
    let mut peer = Replica::load(&r.snapshot())?;
    let base = r.version();
    let mut request = json!({"op":"editFiles","files":[
        {"id":a,"edits":[{"start":9,"delete":8,"text":"lem:given}"}]},
        {"id":b,"edits":[{"start":1,"delete":0,"text":"\\label{lem:given}"}]}
    ]});
    // 1 splits the supplementary character. The first file must stay put.
    assert!(editor::handle(&mut r, &request).is_err());
    assert_eq!(r.text(&a)?, peer.text(&a)?);
    assert_eq!(r.version(), base);
    request["files"][1]["edits"][0]["start"] = json!(16);
    let response = editor::handle(&mut r, &request)?;
    let delta = decode(response["data"].as_str().unwrap())?;
    peer.receive(&delta)?;
    assert_eq!(r.doc.get_changes(&Replica::hashes(&base)?).len(), 1);
    assert_eq!(peer.text(&a)?, "See \\ref{lem:given}");
    assert_eq!(
        peer.text(&b)?,
        "🌿\n\\begin{lemma}\\label{lem:given}\nGiven an object…\n\\end{lemma}"
    );
    assert_eq!(peer.version(), r.version());
    Ok(())
}

#[test]
fn paired_reference_drafts_validate_both_files_before_writing() -> Result<()> {
    let mut r = Replica::new();
    r.set_writer(Some("noether"))?;
    let a = r.new_text("main.tex", "lag")?;
    let b = r.new_text("lemma.tex", "Text")?;
    let mut peer = Replica::load(&r.snapshot())?;
    let base = r.version();
    let mut request = json!({"op":"trackFiles","files":[
        {"id":a,"edits":[{"a":r.mark(&a,0)?,"b":r.mark(&a,3)?,"original":"lag","replacement":"lem:lag"}]},
        {"id":b,"edits":[{"a":r.mark(&b,0)?,"b":r.mark(&b,0)?,"original":"stale","replacement":"\\label{lem:lag}"}]}
    ]});
    assert!(editor::handle(&mut r, &request).is_err());
    assert_eq!(r.version(), base);
    request["files"][1]["edits"][0]["original"] = json!("");
    let response = editor::handle(&mut r, &request)?;
    assert_eq!(response["threads"].as_array().unwrap().len(), 2);
    peer.receive(&decode(response["data"].as_str().unwrap())?)?;
    assert_eq!(r.doc.get_changes(&Replica::hashes(&base)?).len(), 1);
    assert_eq!(peer.text(&a)?, "lag");
    assert_eq!(peer.text(&b)?, "Text");
    for (i, id) in [&a, &b].iter().enumerate() {
        let rows = editor::handle(&mut peer, &json!({"op":"listSuggestions","files":[id]}))?;
        let row = &rows["items"][0];
        assert_eq!(row["id"], response["threads"][i]);
        editor::handle(
            &mut peer,
            &json!({"op":"acceptSuggestion","id":id,"thread":row["id"],
                                        "version":row["version"],"round":row["round"]}),
        )?;
    }
    assert_eq!(peer.text(&a)?, "lem:lag");
    assert_eq!(peer.text(&b)?, "\\label{lem:lag}Text");
    Ok(())
}

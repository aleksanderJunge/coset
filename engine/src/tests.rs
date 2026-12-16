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
    let mut file = a.fork(&base)?;
    file.update(&id, "North and south pole")?;
    a.merge(&mut file)?;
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

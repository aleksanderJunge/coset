//! An external editor supplies bytes, not its causal base. If a replacement
//! looks like an older projection with edits elsewhere, keep it off the wire.
//! Review copies live in the private recovery folder, never in events.
use super::{read_checked, Base, Seen, Workspace};
use crate::store::now_ms;
use anyhow::{ensure, Context, Result};
use coset_core::{digest, uid, Version};
use rusqlite::{params, OptionalExtension};
use serde_json::{json, Value};

/// Interval in the original that the replacement spans. The two comparisons
/// below are byte comparisons only. No offsets are sent to the editor.
fn span(original: &[u8], replacement: &[u8]) -> (usize, usize) {
    let first = original
        .iter()
        .zip(replacement)
        .take_while(|(a, b)| a == b)
        .count();
    let suffix = original[first..]
        .iter()
        .rev()
        .zip(replacement[first..].iter().rev())
        .take_while(|(a, b)| a == b)
        .count();
    (first, original.len() - suffix)
}

fn rewinds(old: &[u8], current: &[u8], proposed: &[u8]) -> bool {
    if old == current || current == proposed {
        return false;
    }
    if old == proposed {
        return true;
    }
    let incoming = span(old, current);
    let outside = span(old, proposed);
    // Require disjoint regions AND a smaller edit against the earlier base.
    // Repeated trailing newlines otherwise make an edit that kept an appended
    // proof look like a disjoint replacement of the earlier version.
    let distance = |n: usize, (a, b): (usize, usize)| 2 * (b - a) + proposed.len() - n;
    if (incoming.1 < outside.0 || outside.1 < incoming.0)
        && distance(old.len(), outside) < distance(current.len(), span(current, proposed))
    {
        return true;
    }
    // Outside edits may bracket the incoming change. Look for an intact span
    // of the old text plus context that no longer exists in the projected
    // version. At the edges of a file the boundary is itself significant.
    let (Ok(old), Ok(current), Ok(proposed)) = (
        std::str::from_utf8(old),
        std::str::from_utf8(current),
        std::str::from_utf8(proposed),
    ) else {
        return false;
    };
    let mut start = incoming.0.saturating_sub(20);
    let mut end = (incoming.1 + 20).min(old.len());
    while !old.is_char_boundary(start) {
        start -= 1;
    }
    while !old.is_char_boundary(end) {
        end += 1;
    }
    let context = &old[start..end];
    let present = |text: &str| {
        if incoming.1 == old.len() {
            text.ends_with(context)
        } else if incoming.0 == 0 {
            text.starts_with(context)
        } else {
            text.contains(context)
        }
    };
    context.len() >= 16 && present(proposed) && !present(current)
}

impl Base {
    pub(super) fn prior_heads(&self, changed: bool) -> Vec<Version> {
        let mut earlier = self.earlier.clone();
        if changed && earlier.last() != Some(&self.version) {
            // Remember the start of the session as well as recent projections.
            // These are heads in an existing journal, not copies of the paper.
            if earlier.len() >= 4 {
                earlier.remove(1);
            }
            earlier.push(self.version.clone());
        }
        earlier
    }
}

impl Workspace {
    pub(super) fn prior_versions(&self, id: &str, prior: Option<&Base>) -> Result<Vec<Version>> {
        let Some(prior) = prior.filter(|p| !p.asset) else {
            return Ok(Vec::new());
        };
        let incoming: bool = self.store.0.query_row(
            "SELECT EXISTS(SELECT 1 FROM incoming_files WHERE id=? AND seq>?)",
            params![id, prior.through],
            |r| r.get(0),
        )?;
        Ok(prior.prior_heads(incoming))
    }

    pub(super) fn hold_if_needed(
        &mut self,
        id: &str,
        base: &Base,
        seen: &Seen,
        data: &[u8],
    ) -> Result<bool> {
        // An external editor can still have the draft we just switched away
        // from open at this path. Its heads do not belong to this replica.
        let previous: Option<Vec<u8>> = self
            .store
            .0
            .query_row(
                "SELECT data FROM live_previous WHERE id=? AND path=?",
                params![id, base.path],
                |row| row.get(0),
            )
            .optional()?;
        if base.earlier.is_empty() && previous.is_none() {
            return Ok(false);
        }
        let current = self.doc.text_at(id, &base.version)?.into_bytes();
        ensure!(
            digest(&current) == base.hash,
            "Could not verify the last disk version of {}",
            base.path
        );
        let repeated: bool = self.store.0.query_row(
            "SELECT EXISTS(SELECT 1 FROM reviews WHERE id=? AND hash=?)",
            params![id, seen.hash],
            |row| row.get(0),
        )?;
        let mut hold =
            repeated || data.is_empty() || (current.len() >= 256 && data.len() < current.len() / 2);
        hold |= previous.is_some_and(|old| rewinds(&old, &current, data));
        for heads in base.earlier.iter().rev() {
            if hold {
                break;
            }
            let old = self.doc.text_at(id, heads)?;
            hold = rewinds(old.as_bytes(), &current, data);
        }
        if !hold {
            return Ok(false);
        }
        // Persist and verify BOTH byte sequences before touching the observed
        // file. The ordinary checked write path repeats the hash comparison.
        // On interruption the same (file,path,digest) can be staged again.
        self.backup(&base.path, data)?;
        self.backup(&base.path, &current)?;
        self.store.0.execute(
            "INSERT INTO reviews(token,id,path,hash,recorded) VALUES(?,?,?,?,?)
             ON CONFLICT(id,path,hash) DO NOTHING",
            params![uid(), id, base.path, seen.hash, now_ms()],
        )?;
        let observed = Base {
            hash: seen.hash.clone(),
            stamp: Some(seen.stamp.clone()),
            ..base.clone()
        };
        self.write_file(id, &current, base.clone(), Some(observed))?;
        Ok(true)
    }

    pub fn reviews(&self) -> Result<Vec<Value>> {
        let mut stmt = self
            .store
            .0
            .prepare("SELECT token,id,path,recorded FROM reviews ORDER BY recorded DESC,token")?;
        let rows = stmt.query_map([], |r| {
            Ok(
                json!({"token":r.get::<_,String>(0)?, "id":r.get::<_,String>(1)?,
                "path":r.get::<_,String>(2)?, "recorded":r.get::<_,i64>(3)?}),
            )
        })?;
        let mut result = Vec::new();
        for row in rows {
            let item = row?;
            if self.file_is_allowed(item["path"].as_str().unwrap_or("")) {
                result.push(item);
            }
        }
        Ok(result)
    }

    pub fn review(&self, id: &str, token: &str) -> Result<Value> {
        let (path, hash): (String, String) = self
            .store
            .0
            .query_row(
                "SELECT path,hash FROM reviews WHERE token=? AND id=?",
                params![token, id],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .optional()?
            .context("This save has already been reviewed.")?;
        ensure!(
            self.file_is_allowed(&path),
            "That path is excluded on this Mac."
        );
        let bytes = read_checked(&self.recovered_path(&path, &hash)?, false)
            .context("The recovery copy could not be opened.")?;
        ensure!(
            digest(&bytes) == hash,
            "The recovery copy has changed. Check Recovered Files."
        );
        Ok(json!({"path":path,"seq":self.store.latest()?,"text":String::from_utf8(bytes)?}))
    }

    pub fn dismiss(&self, id: &str, token: &str) -> Result<()> {
        ensure!(
            self.store.0.execute(
                "DELETE FROM reviews WHERE token=? AND id=?",
                params![token, id]
            )? == 1,
            "This save has already been reviewed."
        );
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn distinguishes_reload_from_disjoint_edits_to_an_old_buffer() {
        let old = b"First section.\nFinal section.\n";
        let current = b"First section.\nFinal section.\nA proof.\n";
        assert!(rewinds(old, current, old));
        assert!(rewinds(
            old,
            current,
            b"Updated first section.\nFinal section.\n"
        ));
        assert!(!rewinds(
            old,
            current,
            b"Updated first section.\nFinal section.\nA proof.\n"
        ));
        assert!(!rewinds(
            old,
            current,
            b"First section.\nFinal section.\nA proof.\nNext.\n"
        ));
        assert!(rewinds(b"blue cat", b"big blue cat", b"blue dog"));
        assert!(rewinds(b"big blue cat", b"blue cat", b"big blue dog"));
    }
}

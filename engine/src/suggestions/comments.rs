//! Moving a discussion is a separate, versioned choice. The original
//! quotation, replies and approved source are never overwritten.
use super::*;

#[derive(Serialize, Deserialize)]
struct Placement {
    a: String,
    b: String,
    original: String,
    last: String,
    author: String,
    time: u64,
}

pub(super) struct CommentPlacement {
    pub version: String,
    pub detail: Value,
    pub ambiguous: bool,
}

impl Proposal {
    pub(super) fn pin_last(&mut self, doc: &Replica, id: &str, end: usize) -> Result<()> {
        if let Some(last) = self.original.chars().last() {
            self.last = Some(doc.mark(id, end.checked_sub(last.len_utf16()).context(STALE)?)?);
        }
        Ok(())
    }
}

impl Replica {
    /// Every outstanding placement participates in the review version.
    /// Two disconnected readers may have independently chosen different
    /// passages. In that case preserve the original quotation until a
    /// reviewer explicitly selects a new location on the merged document.
    pub(super) fn comment_placement(
        &self,
        obj: &ObjId,
        p: &mut Proposal,
    ) -> Result<Option<CommentPlacement>> {
        if p.original != p.replacement {
            return Ok(None);
        }
        let mut placements = self.doc.get_all(obj, "placement")?;
        if placements.is_empty() {
            return Ok(None);
        }
        placements.sort_by_key(|(_, op)| op.to_string());
        let keys = placements
            .iter()
            .map(|(_, op)| op.to_string())
            .collect::<Vec<_>>()
            .join(",");
        let version = digest(keys.as_bytes());
        let mut chosen: Option<Placement> = None;
        for (v, _) in placements {
            let item: Placement =
                serde_json::from_str(v.to_str().context("Invalid comment location")?)?;
            ensure!(
                !item.original.is_empty()
                    && item.original.len() <= MAX_TEXT
                    && item.a.len() <= 512
                    && item.b.len() <= 512
                    && item.last.len() <= 512,
                "Invalid comment location"
            );
            if let Some(first) = &chosen {
                if (
                    first.a.as_str(),
                    first.last.as_str(),
                    first.original.as_str(),
                ) != (item.a.as_str(), item.last.as_str(), item.original.as_str())
                {
                    return Ok(Some(CommentPlacement {
                        version,
                        detail: json!({"ambiguous":true}),
                        ambiguous: true,
                    }));
                }
            }
            chosen = Some(item);
        }
        let item = chosen.context("Missing comment location")?;
        let detail = json!({"author":item.author, "time":item.time, "from":p.original});
        p.a = item.a;
        p.b = item.b;
        p.last = Some(item.last);
        p.original = item.original;
        p.replacement.clone_from(&p.original);
        Ok(Some(CommentPlacement {
            version,
            detail,
            ambiguous: false,
        }))
    }

    pub(super) fn reattach_comment(
        &mut self,
        obj: &ObjId,
        id: &str,
        mut p: Proposal,
        ambiguous: bool,
        v: &Value,
    ) -> Result<()> {
        ensure!(
            p.original == p.replacement,
            "Only a comment can move to another passage."
        );
        let source = self.text(id)?.encode_utf16().collect::<Vec<_>>();
        ensure!(
            ambiguous || p.span(self, id, &source).is_err(),
            "This comment is already attached."
        );
        p.a = string(v, "a")?.into();
        p.b = string(v, "b")?.into();
        p.original = string(v, "original")?.into();
        p.replacement.clone_from(&p.original);
        p.last = None;
        ensure!(
            !p.original.is_empty() && p.valid(),
            "Select a passage of up to 64 KiB in the same file."
        );
        let (_, end) = p.span(self, id, &source)?;
        p.pin_last(self, id, end)?;
        let item = Placement {
            a: p.a,
            b: p.b,
            last: p.last.context(STALE)?,
            original: p.original,
            author: self.writer().unwrap_or("").to_string(),
            time: v["time"].as_u64().unwrap_or_default(),
        };
        self.doc
            .put(obj, "placement", serde_json::to_string(&item)?)?;
        Ok(())
    }
}

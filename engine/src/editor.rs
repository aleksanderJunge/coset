//! Small, Mac-independent editor adapter. Positions are UTF-16 code units.
//! A handle belongs to one UI thread. Changes are applied locally before IPC.
use super::*;
use serde_json::{json, Value};
use std::ffi::{c_char, CStr, CString};
use std::panic::{catch_unwind, AssertUnwindSafe};

fn string<'a>(v: &'a Value, k: &str) -> Result<&'a str> {
    v[k].as_str().with_context(|| format!("Missing {k}"))
}
fn index(v: &Value, k: &str) -> Result<usize> {
    Ok(v[k].as_u64().with_context(|| format!("Missing {k}"))? as usize)
}

pub fn handle(replica: &mut Replica, request: &Value) -> Result<Value> {
    let op = string(request, "op")?;
    let id = request["id"].as_str().unwrap_or("");
    match op {
        "prepareProject" => {
            records::seed_by(string(request, "text")?, request["username"].as_str())
        }
        "setWriter" => {
            let username = string(request, "username")?;
            replica.set_writer((!username.is_empty()).then_some(username))?;
            Ok(json!({}))
        }
        "roomID" => Ok(json!({"room":records::RecordKey::parse(string(request,"key")?)?.room()})),
        "receive" => {
            let before = replica.version();
            replica.receive(&decode(string(request, "data")?)?)?;
            let changed = replica.version() != before;
            Ok(json!({"changed":changed}))
        }
        "entries" => {
            let mut files = replica.entries()?;
            if let Some(rules) = request["rules"].as_str().filter(|s| !s.is_empty()) {
                let policy = paths::Policy::parse(rules)?;
                files.retain(|f| policy.allowed(&f.path));
            }
            Ok(json!({"files":files}))
        }
        "checkPath" => {
            let path = string(request, "path")?;
            check_path(path)?;
            let asset = request["asset"].as_bool().unwrap_or(false);
            ensure!(
                paths::file_type(path) == Some(asset),
                "Choose a supported {} extension.",
                if asset { "asset" } else { "source" }
            );
            let policy = paths::Policy::parse(request["rules"].as_str().unwrap_or(""))?;
            ensure!(
                policy.allowed(path),
                "That name is excluded by .cosetignore or a reserved folder."
            );
            Ok(json!({}))
        }
        "text" => Ok(json!({"text":replica.text(id)?})),
        "listSuggestions" => {
            let mut rows = vec![];
            for id in request["files"]
                .as_array()
                .context("Missing files")?
                .iter()
                .filter_map(Value::as_str)
            {
                let result = replica.suggestion_request(id, "suggestions", request)?;
                for mut row in result["items"]
                    .as_array()
                    .context("Missing suggestions")?
                    .iter()
                    .cloned()
                {
                    row["file"] = json!(id);
                    rows.push(row);
                }
            }
            Ok(json!({"items": rows}))
        }
        "track" | "suggestions" | "propose" | "replySuggestion" | "acceptSuggestion"
        | "closeSuggestion" | "reopenSuggestion" | "reattachComment" => {
            replica.suggestion_request(id, op, request)
        }
        "mark" => Ok(json!({"a":replica.mark(id,index(request,"start")?)?,
                          "b":replica.mark(id,index(request,"end")?)?})),
        "resolve" => Ok(json!({"start":replica.resolve(id,string(request,"a")?)?,
                             "end":replica.resolve(id,string(request,"b")?)?})),
        "edit" | "batchEdit" | "create" | "rename" | "delete" => {
            let base = replica.version();
            let mut out_id = id.to_owned();
            match op {
                "edit" => replica.splice(
                    id,
                    index(request, "start")?,
                    index(request, "delete")?,
                    string(request, "text")?,
                )?,
                "batchEdit" => {
                    let edits = request["edits"]
                        .as_array()
                        .context("Missing edits")?
                        .iter()
                        .map(|edit| {
                            Ok((
                                index(edit, "start")?,
                                index(edit, "delete")?,
                                string(edit, "text")?,
                            ))
                        })
                        .collect::<Result<Vec<_>>>()?;
                    replica.splice_many(id, &edits)?;
                    if request["restoring"] == true {
                        replica.mark_restore();
                    }
                }
                "create" => {
                    out_id = replica.new_text(
                        string(request, "path")?,
                        request["text"].as_str().unwrap_or(""),
                    )?
                }
                "rename" => replica.rename(id, string(request, "path")?)?,
                "delete" => replica.remove(id)?,
                _ => unreachable!(),
            }
            if matches!(op, "create" | "rename" | "delete") {
                replica.mark_structure();
            }
            let bytes = replica.delta(&base)?;
            Ok(json!({"id":out_id,"data":encode(&bytes),"token":digest(&bytes)}))
        }
        _ => bail!("Unknown operation {op}"),
    }
}

#[no_mangle]
pub extern "C" fn coset_create() -> *mut Replica {
    Box::into_raw(Box::new(Replica::new()))
}

/// # Safety
/// Handle is unique, returned by coset_create, and has not been freed.
#[no_mangle]
pub unsafe extern "C" fn coset_destroy(r: *mut Replica) {
    if !r.is_null() {
        drop(Box::from_raw(r))
    }
}

/// # Safety
/// Handle is live and exclusively held. Input is a valid, null-terminated UTF-8
/// string. Caller owns the returned buffer and releases it via coset_release.
#[no_mangle]
pub unsafe extern "C" fn coset_call(r: *mut Replica, input: *const c_char) -> *mut c_char {
    let response = catch_unwind(AssertUnwindSafe(|| -> Result<Value> {
        ensure!(!r.is_null() && !input.is_null(), "Invalid handle");
        let s = CStr::from_ptr(input).to_str()?;
        handle(&mut *r, &serde_json::from_str(s)?)
    }));
    let value = match response {
        Ok(Ok(v)) => v,
        Ok(Err(e)) => json!({"error":format!("{e:#}")}),
        Err(_) => json!({"error":"Replica rejected the operation. Reopen this project."}),
    };
    CString::new(value.to_string()).unwrap().into_raw()
}

/// # Safety
/// Pointer came from coset_call and is released exactly once.
#[no_mangle]
pub unsafe extern "C" fn coset_release(ptr: *mut c_char) {
    if !ptr.is_null() {
        drop(CString::from_raw(ptr))
    }
}

/// # Safety
/// `bytes` is readable for `len` bytes, or is null when len is zero.
/// Release the returned C string with coset_release.
#[no_mangle]
pub unsafe extern "C" fn coset_digest(bytes: *const u8, len: usize) -> *mut c_char {
    let data = if len == 0 || bytes.is_null() {
        &[][..]
    } else {
        std::slice::from_raw_parts(bytes, len)
    };
    CString::new(digest(data))
        .expect("hexadecimal digest")
        .into_raw()
}

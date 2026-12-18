#!/usr/bin/env python3
"""A new wallet, two independent live folders and a disposable loopback relay."""
import json
from pathlib import Path
import sqlite3
import subprocess
from tempfile import TemporaryDirectory

import replicas as r
from history import connect, edit, merged, utf16
from timeline import current, rows, text


def wallet(step, data):
    # The test code and project credentials only move over private pipes.
    result = subprocess.run(
        [".build/AccountRecoverySmoke", step], env=r.ENV, input=json.dumps(data),
        check=True, stdout=subprocess.PIPE, text=True, timeout=30
    )
    return json.loads(result.stdout)


def paper(root, user, name, access):
    home = root / user
    folder = home / name
    folder.mkdir(parents=True)
    r.ENV.update(HOME=str(home), COSET_HOME=str(home / "support"))
    member = connect(folder, access)
    assert Path(member.hello["state"]).resolve().is_relative_to(home.resolve())
    return member


def exercise(root):
    db = root / "relay.sqlite"
    r.ENV.update(HOME=str(root), COSET_HOME=str(root / "test"))
    server, port = r.relay(db)

    def issue():
        return subprocess.check_output(
            [r.EXE, "issue-activation", "--store", db], env=r.ENV, text=True
        ).strip()

    filename = root / "transfer.corec"
    original = wallet("create", dict(first=issue(), second=issue(), file=str(filename)))
    restore = dict(file=str(filename), code=original.pop("code"), former=original.pop("former"))
    old = paper(root, "first", "owned", original["a"])
    coauthor = paper(root, "other", "owned", original["b"])
    invited = paper(root, "other", "invited", original["c"])
    initial = "First paper.\n"
    merged([old, coauthor], initial)
    key = current(old)["main.tex"]["id"]
    edit(old, key, 0, "One. ")
    expected = "One. " + initial
    merged([old, coauthor], expected)
    old.request("pause")
    r.wait_for(lambda: not old.request("status")["sync"]["online"], msg="old installation offline")
    offline = "Not uploaded yet. "
    edit(old, key, utf16("One. "), offline)
    local_only = "One. " + offline + initial
    r.wait_for(lambda: r.public_file(old.path) == local_only and
               old.request("status")["sync"]["pending"] > 0, msg="private edit is still queued")
    old.close()
    # Subsequent peer changes must reach the new installation from the
    # server, even though the backup predates all of this paper's edits.
    edit(coauthor, key, utf16(expected), "Later proof.\n")
    expected += "Later proof.\n"
    merged([coauthor], expected)
    other_key = current(invited)["main.tex"]["id"]
    edit(invited, other_key, 0, "Two. ")
    merged([invited], "Two. Second paper.\n")
    coauthor.close()
    invited.close()
    r.stop(server)
    fresh = root / "new"
    fresh.mkdir()
    r.ENV.update(HOME=str(fresh), COSET_HOME=str(fresh / "support"))
    assert wallet("offline", restore) == {"ok": True}
    print("ok  Interrupted restore with an unreachable server kept the new wallet empty", flush=True)
    server, _ = r.relay(db, port)
    recovered = wallet("restore", restore)
    print("ok  Restore honored removal and kept a later invitation pending until accepted", flush=True)
    assert recovered["a"] == original["a"] and recovered["c"]["key"] == original["c"]["key"]
    assert recovered["c"]["username"] == "ada" and recovered["c"]["ticket"] != original["c"]["ticket"]
    a = paper(root, "new", "owned", recovered["a"])
    b = paper(root, "new", "invited", recovered["c"])
    merged([a], expected)
    merged([b], "Two. Second paper.\n")
    history = rows(a, expanded=True)
    assert len(history) >= 3 and text(a, history[-1]["version"], key) == initial
    assert text(a, history[0]["version"], key) == expected
    assert len(rows(b, expanded=True)) >= 2
    r.ENV.update(HOME=str(root / "other"), COSET_HOME=str(root / "other/support"))
    peer = connect(root / "other/owned")
    edit(a, key, 0, "From a new Mac. ")
    expected = "From a new Mac. " + expected
    merged([a, peer], expected)
    edit(peer, key, utf16(expected), "Reviewed.\n")
    merged([a, peer], expected + "Reviewed.\n")
    assert r.public_file(root / "first/owned") == local_only
    assert offline not in r.public_file(a.path)
    # Account recovery leaves the first Mac signed in. If found later,
    # its real unsent edit must upload once, without replaying older text.
    r.ENV.update(HOME=str(root / "first"), COSET_HOME=str(root / "first/support"))
    returning = r.Client(root / "first/owned")
    assert returning.request("status")["sync"]["paused"]
    returning.request("resume")
    final = expected.replace("One. ", "One. " + offline) + "Reviewed.\n"
    merged([returning, a, peer], final)
    assert final.count(offline) == 1
    print("ok  Unsent work stayed on the original Mac and joined both other writers exactly once on reconnect", flush=True)
    with sqlite3.connect(db) as store:
        assert store.execute("SELECT COUNT(*) FROM accounts").fetchone()[0] == 2
        assert store.execute("SELECT COUNT(*) FROM activations").fetchone()[0] == 0
    for part in root.glob("relay.sqlite*"):
        contents = part.read_bytes()
        assert restore["code"].encode() not in contents and filename.read_bytes() not in contents
    print("ok  Fresh process restored owned and invited papers, history and two-way editing with the original offline", flush=True)


if __name__ == "__main__":
    with TemporaryDirectory(prefix="coset-recovery-check-") as directory:
        try:
            exercise(Path(directory))
        finally:
            for client in r.clients.copy():
                try:
                    client.close()
                except Exception:
                    pass
            for process in r.processes:
                r.stop(process)

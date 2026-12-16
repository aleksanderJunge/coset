#!/usr/bin/env python3
"""Exercise encrypted backups and rollback in an isolated Coset deployment."""
from contextlib import closing
import hashlib
import json
import os
from pathlib import Path
import sqlite3
import subprocess as sp
from tempfile import TemporaryDirectory

from history import connect, edit, isolated, merged
import replicas as r


def fixture_key(tmp):
    # This test owns an isolated GnuPG home, including its temporary agent.
    sp.run(["gpg", "--no-options", "--batch", "--pinentry-mode", "loopback", "--passphrase", "",
            "--quick-generate-key", "Coset backup fixture", "rsa2048", "encr", "1d"], check=True)
    public = tmp / "recipient.gpg"
    public.write_bytes(sp.check_output(["gpg", "--no-options", "--export", "Coset backup fixture"]))
    assert public.stat().st_size
    return public


def command(*args, denied=False):
    result = sp.run(["deploy/coset-backup", *args], stdout=sp.PIPE, stderr=sp.PIPE, text=True)
    if denied:
        assert result.returncode, "An invalid restore request was accepted"
        return
    assert result.returncode == 0, result.stderr
    return json.loads(result.stdout)


def frame_info(db):
    with closing(sqlite3.connect(db)) as conn:
        return conn.execute("SELECT COUNT(*),max(seq) FROM frames").fetchone()


def epoch(db):
    with closing(sqlite3.connect(db)) as conn:
        return conn.execute("SELECT epoch FROM rooms").fetchone()[0]


def exercise(tmp):
    r.ENV["COSET_HOME"] = str(tmp / "private-state")
    public = fixture_key(tmp)
    paths = {name: tmp / name for name in ("A", "B", "C", "Return", "Denied")}
    for path in paths.values():
        path.mkdir()
    original = tmp / "original.sqlite"
    server, port = r.relay(original)
    directory, access = r.fixture(original)
    room = access["a"]["room"]
    a = connect(paths["A"], access["a"])
    b = connect(paths["B"], access["b"], legacy=True)
    merged([a, b], "The field is quiet.")
    # An unredeemed key and an outstanding invitation at the backup boundary.
    sp.run([r.EXE, "issue-activation", "--store", original], env=r.ENV, stdout=sp.DEVNULL, check=True)
    with closing(sqlite3.connect(original)) as db, db:
        db.execute("INSERT INTO accounts VALUES('pending','fake','public',1)")
        db.execute("INSERT INTO members VALUES(?,'pending','unused',NULL,1)", (room,))
    archive = tmp / "relay.gpg"
    counts = command("save", "--store", original, "--recipient", public, "--output", archive)
    assert counts["activations"] == 1 and counts["members"] == 4 and counts["frames"] == 1
    assert archive.stat().st_mode & 0o077 == 0 and b"SQLite format" not in archive.read_bytes()
    assert counts["sha256"] == hashlib.sha256(archive.read_bytes()).hexdigest()
    source = ["--archive", archive, "--sha256", counts.pop("sha256")]
    assert command("verify", *source) == counts
    membership = command("verify", *source, "--list-members")
    assert membership == {room: ["ada", "bruno", "celine"]}
    old_epoch = epoch(original)
    assert old_epoch
    approved = tmp / "approved.json"
    copy = tmp / "candidate.sqlite"
    command("verify", *source[:-1], "0" * 64, denied=True)
    command("prepare", *source, "--owners-only", "--output", original, denied=True)
    stale = tmp / "stale.sqlite"
    sidecar = tmp / "stale.sqlite-wal"
    sidecar.write_bytes(b"belongs to an earlier database")
    command("prepare", *source, "--owners-only", "--output", stale, denied=True)
    assert not stale.exists() and sidecar.read_bytes() == b"belongs to an earlier database"
    broken = tmp / "truncated.gpg"
    broken.write_bytes(archive.read_bytes()[:64])
    command("prepare", "--archive", broken, "--sha256", hashlib.sha256(broken.read_bytes()).hexdigest(),
            "--owners-only", "--output", copy, denied=True)
    assert not copy.exists()
    command("prepare", *source, "--output", copy, denied=True)
    for invalid in (["ada", "pending"], ["bruno"], ["ada", "unknown"]):
        approved.write_text(json.dumps({room: invalid}))
        command("prepare", *source, "--approved", approved, "--output", copy, denied=True)
        assert not copy.exists()
    assert epoch(original) == old_epoch
    approved.write_text(json.dumps(membership))
    result = command("prepare", *source, "--approved", approved, "--output", copy)
    assert result["activations"] == 0 and result["members"] == 3
    assert old_epoch != epoch(copy) and copy.stat().st_mode & 0o077 == 0
    print("ok  Encrypted online snapshot, trusted digest, new generations, no overwrite or revived codes", flush=True)

    # After the snapshot, A makes changes that reach B and then goes offline.
    key = next(x["id"] for x in a.request("files")["files"] if x["path"] == "main.tex")
    edit(a, key, 4, "blue ")
    merged([a, b], "The blue field is quiet.")
    figure = bytes(range(256)) * 300
    (paths["A"] / "figure.png").write_bytes(figure)
    a.request("flush")
    r.wait_for(lambda: (paths["B"] / "figure.png").read_bytes() == figure and b.synced())
    before = frame_info(original)
    # The other writer may still be running 0.4. They can carry an encrypted
    # name through a server recovery even without a history UI.
    name = "Approved before the service interruption"
    bookmark = a.request("nameVersion", name=name)
    r.wait_for(lambda: b.request("files")["seq"] >= bookmark["seq"] and a.synced() and b.synced(),
               msg="old peer retained name")
    b.close()
    # The old service acknowledges one more change while only A is connected.
    # This is absent from both the backup and B's otherwise up-to-date cache.
    unique = "Field notes. "
    edit(a, key, 0, unique)
    merged([a], unique + "The blue field is quiet.")
    assert frame_info(original)[0] == before[0] + 2
    a.close()
    r.stop(server)

    # C adds a different ending and figure before B returns. Force the restored
    # relay to reuse positions at least as high as B's acknowledged cursor.
    server, _ = r.relay(copy, port)
    c = connect(paths["C"], access["c"])
    merged([c], "The field is quiet.")
    edit(c, key, len("The field is quiet."), " End.")
    (paths["C"] / "second.png").write_bytes(b"second")
    c.request("flush")
    r.wait_for(lambda: c.synced() and frame_info(copy)[1] >= before[1])
    b = connect(paths["B"], legacy=True)
    expected = "The blue field is quiet. End."
    merged([b, c], expected)
    fresh = connect(paths["Return"], access["a"])
    merged([fresh, b, c], expected)
    for writer in (fresh, b, c):
        r.wait_for(lambda: (writer.path / "figure.png").read_bytes() == figure
                   and (writer.path / "second.png").read_bytes() == b"second")
    complete = frame_info(copy)
    assert complete[0] == 8, complete
    for client in (fresh, c):
        r.wait_for(lambda: client.request("timeline", named=True)["versions"], msg="name after recovery")
        named = client.request("timeline", named=True)["versions"]
        assert len(named) == 1 and named[0]["name"] == name and named[0]["version"] == bookmark["version"]
        assert named[0]["uploader"] == "bruno", "the recovering account is the uploader"
        assert named[0]["author"] == "ada", "credit must stay with the original writer"
        recovered = client.request("history", id=key, expanded=True)["revisions"]
        assert any(v["author"] == "ada" and v["uploader"] == "bruno" for v in recovered)
        current = client.request("blame", id=key)["revisions"]
        assert {v["author"] for v in current} == {"ada", "celine"}
        assert any(v["author"] == "ada" and v["uploader"] == "bruno" for v in current)
        folder = Path(client.request("exportVersion", version=named[0]["version"])["folder"])
        assert (folder / "main.tex").read_text() == "The blue field is quiet."
        assert (folder / "figure.png").read_bytes() == figure and not (folder / "second.png").exists()
    print("ok  A returning peer recovered the encrypted name and exact pre-outage folder", flush=True)
    for client in (fresh, b, c):
        client.close()
    r.stop(server)
    server, _ = r.relay(copy, port)
    b, c = connect(paths["B"]), connect(paths["C"])
    merged([b, c], expected)
    assert frame_info(copy) == complete
    print("ok  Surviving peer restored text and assets without the author, late join and second restart", flush=True)
    a = connect(paths["A"])
    merged([a, b, c], unique + expected)
    assert frame_info(copy)[0] == complete[0] + 1
    for client in (a, b, c):
        r.wait_for(lambda: client.request("timeline", named=True)["versions"], msg="reindexed named version")
        mark = client.request("timeline", named=True)["versions"]
        assert len(mark) == 1 and mark[0]["version"] == bookmark["version"] and mark[0]["uploader"] == "bruno"
    c.close()
    print("ok  A change missing on every returning Mac appeared exactly once when its original Mac rejoined",
          flush=True)

    directory.stdin.write("remove\n")
    directory.stdin.flush()
    assert directory.stdout.readline().strip() == "removed"
    for client in (a, b):
        client.close()
    r.stop(server)
    # The operator's independently reviewed list excludes the later removal.
    approved.write_text(json.dumps({room: ["ada", "bruno"]}))
    restricted = tmp / "restricted.sqlite"
    command("prepare", *source, "--approved", approved, "--output", restricted)
    assert epoch(restricted) not in [old_epoch, epoch(copy)]
    server, _ = r.relay(restricted, port)
    blocked = r.Client(paths["Denied"])
    blocked.request(**access["c"])
    r.wait_for(lambda: "access" in blocked.request("status")["sync"]["links"][0]["note"])
    assert not (blocked.path / "main.tex").exists()
    owners = tmp / "owners.sqlite"
    assert command("prepare", *source, "--owners-only", "--output", owners)["members"] == 1
    print("ok  Reviewed access, removed member denied on reconnect, owners-only recovery", flush=True)


if __name__ == "__main__":
    with TemporaryDirectory(prefix="coset-gpg-", dir="/tmp") as keydir:
        os.environ["GNUPGHOME"] = keydir
        try:
            isolated(exercise)
        finally:
            sp.run(["gpgconf", "--homedir", keydir, "--kill", "gpg-agent"], check=True)

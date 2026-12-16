#!/usr/bin/env python3
"""Opt-in live test. Run only on a server you operate. Secret comes from stdin.

Usage: python3 tests/remote.py path/to/coset wss://host/sync < /secure/token
A small encrypted test room will be created on the server.
"""
from pathlib import Path
import sys
import tempfile
from replicas import Client, ENV, clients, processes, stop, wait_for


def run(root, url, key):
    ENV["COSET_HOME"] = str(root/"data")
    a,b,c = root/"origin", root/"guest", root/"late"
    for folder in (a,b,c):
        folder.mkdir()
    original = "A quiet signal."
    (a/"paper.txt").write_text(original)
    host = Client(a)
    host.request("share", mode="relay", url=url)
    def denied():
        link = host.request("status")["sync"]["links"][0]
        return not link["online"] and "creation token" in link.get("note", "")
    try:
        wait_for(denied,timeout=12,msg="refuse unauthenticated room creation")
    except AssertionError:
        print("Connection status",host.request("status")["sync"]["links"][0])
        log=Path(host.hello["state"])/"agent.log"
        if log.exists(): print(log.read_text()[-450:])
        raise
    print("ok  Creation requires authorization", flush=True)
    host.request("disconnect")
    room = host.request("share", mode="relay",url=url,createToken=key)["code"]
    wait_for(host.synced,timeout=20,msg="verified TLS and encrypted upload")
    assert key not in room
    for f in Path(host.hello["state"]).glob("replica.sqlite*"):
        assert key.encode() not in f.read_bytes()
    guest = Client(b)
    guest.request("join",code=room)
    wait_for(lambda:(b/"paper.txt").read_text()==original,timeout=15,msg="joining without owner credential")
    wait_for(guest.synced)
    f = guest.request("files")["files"][0]["id"]
    pos = guest.request("mark",id=f,start=2,end=7)
    guest.request("presence",value={"name":"Test","session":"temp","file":f,"a":pos["a"],"b":pos["b"],"seq":1})
    m = host.read(lambda msg:msg["type"]=="presence")
    v = host.request("resolve",id=f,a=m["value"]["a"],b=m["value"]["b"])
    assert (v["start"],v["end"])==(2,7)
    print("ok  Remote guest and cursor anchors over WSS", flush=True)
    host.close()
    s = guest.request("text",id=f)
    guest.request("edit",seq=s["seq"],id=f,start=2,delete=5,text="clear")
    wait_for(guest.synced,timeout=15,msg="persist guest edit")
    guest.close()
    late = Client(c)
    late.request("join",code=room)
    wait_for(lambda:(c/"paper.txt").read_text()=="A clear signal.",timeout=20,msg="late join when all other peers offline")
    assert late.events==[]
    print("ok  Offline author, persisted edit, late join without cursor history",flush=True)


if __name__=="__main__":
    if len(sys.argv)!=3 or not sys.argv[2].startswith("wss://"):
        raise SystemExit("Pass a CLI path and your wss:// endpoint.")
    credential=sys.stdin.readline().strip()
    if not credential:
        raise SystemExit("An owner token is required on standard input.")
    with tempfile.TemporaryDirectory(prefix="coset-wss-") as root:
        try:
            run(Path(root),sys.argv[2],credential)
        finally:
            for c in clients.copy():
                try: c.close()
                except Exception: pass
            for proc in processes: stop(proc)

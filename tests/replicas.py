#!/usr/bin/env python3
"""Real loopback peers. No access to existing projects, credentials or public hosts."""
from pathlib import Path
from queue import Queue, Empty
from subprocess import Popen, PIPE, run
from tempfile import TemporaryDirectory
from threading import Thread
import json
import os
import sqlite3
import sys
import time

EXE = Path(sys.argv[1] if len(sys.argv)>1 else "target/release/coset").resolve()
ENV = dict(os.environ)
processes = []
clients = []

def wait_for(fn, timeout=9, msg="condition"):
    limit = time.monotonic() + timeout
    last = None
    while time.monotonic() < limit:
        try:
            last = fn()
        except (FileNotFoundError, ConnectionError):
            last = None
        if last:
            return last
        time.sleep(0.06)
    raise AssertionError(f"Timed out waiting for {msg}: {last}")

def launch(*args):
    p=Popen([EXE,*args],stdin=PIPE,stdout=PIPE,stderr=PIPE,env=ENV,text=True,bufsize=1)
    processes.append(p)
    return p

def stop(p):
    if p.poll() is None:
        p.terminate()
        try:p.wait(2)
        except Exception:
            p.kill()
            p.wait()

class Client:
    def __init__(self, path):
        self.path=path
        self.proc=launch("connect",path)
        self.messages=Queue()
        self.id=0
        self.status={}
        self.events=[]
        self.thread=Thread(target=self.consume, daemon=True)
        self.thread.start()
        self.hello=self.read(lambda msg: msg["type"]=="hello")
        clients.append(self)
    def consume(self):
        for line in self.proc.stdout:
            m=json.loads(line)
            self.messages.put(m)
    def read(self, test, timeout=7):
        until=time.monotonic()+timeout
        while time.monotonic()<until:
            try: msg=self.messages.get(timeout=0.1)
            except Empty:
                if self.proc.poll() is not None:
                    raise RuntimeError("Client stopped: "+self.proc.stderr.read())
                continue
            if msg["type"]=="status":self.status=msg
            if test(msg):return msg
            if msg["type"]=="presence":self.events.append(msg)
        raise TimeoutError(f"RPC timeout in {self.path.name}. Last service state {self.status}")
    def request(self,op,**params):
        self.id+=1
        self.proc.stdin.write(json.dumps(dict(params,op=op,rid=self.id))+"\n")
        self.proc.stdin.flush()
        m=self.read(lambda m:m["type"]=="reply" and m["rid"]==self.id)
        assert m["ok"],m.get("error")
        return m["result"]
    def synced(self):
        state=self.request("status")
        assert not state.get("error"),state
        return state["sync"].get("synced")
    def close(self):
        if self.proc.poll() is None:
            try:self.request("stop")
            finally:stop(self.proc)
        if self in clients:clients.remove(self)
        time.sleep(.09)

def public_file(folder):
    return (folder/"main.tex").read_text()

def relay(db,address="127.0.0.1:0"):
    proc=launch("relay","--bind",address,"--store",db)
    msg=proc.stdout.readline().strip()
    if not msg: raise RuntimeError(proc.stderr.read())
    return proc,msg.split()[-1]

def exercise(tmp):
    ENV["COSET_HOME"]=str(tmp/"db")
    a,b,c,d=[tmp/name for name in ("Writer","Reviewer","Late peer","Via direct host")]
    for path in [a,b,c,d]:path.mkdir()
    original="The field is quiet."
    (a/"main.tex").write_text(original)
    (a/"figures").mkdir()
    (a/"figures"/"experiment.png").write_bytes(b"secret media bytes\0"*1024)
    (a/"references.bib").write_text("@book{coset, title={Coset}}")
    (a/".env").write_text("never shared")
    # A configured Git remote must not impact offline support.
    run(["git","init","-q","-b","main",str(a)],check=True)
    run(["git","-C",str(a),"remote","add","origin",str(tmp/"unused.git")],check=True)
    db=tmp/"relay.sqlite"
    r,url=relay(db)
    alice=Client(a)
    invitation=alice.request("share",mode="relay",url=url)["code"]
    wait_for(alice.synced,msg="original upload")
    bob=Client(b)
    bob.request("join",code=invitation)
    wait_for(lambda:public_file(b)==original,msg="initial source")
    wait_for(bob.synced)
    assert (b/"figures"/"experiment.png").read_bytes()==(a/"figures"/"experiment.png").read_bytes()
    assert not (b/".env").exists() and not (b/".git").exists()
    print("ok  Initial sync, binary assets, ignored files and Git coexistence",flush=True)
    shared_id=next(x["id"] for x in bob.request("files")["files"] if x["path"]=="main.tex")
    presence=dict(file=shared_id,session="Alice-session",name="A writer",a="abc",b="def",seq=3)
    alice.request("presence",value=presence)
    got=bob.read(lambda m:m["type"]=="presence")
    assert got["value"]==presence
    print("ok  Live presence through independent clients",flush=True)
    alice.request("pause")
    bob.request("pause")
    (a/"main.tex").write_text("The blue field is quiet.")
    (b/"main.tex").write_text("The field is very quiet.")
    alice.request("flush")
    bob.request("flush")
    alice.close()
    bob.close()
    assert public_file(a)!=public_file(b)
    alice=Client(a)
    alice.request("resume")
    wait_for(alice.synced)
    alice.close()
    # No overlap between the writers. Relay must retain the change.
    stop(r)
    r,_=relay(db,url.removeprefix("ws://"))
    bob=Client(b)
    bob.request("resume")
    expected="The blue field is very quiet."
    wait_for(lambda:public_file(b)==expected,msg="offline merge on Bob")
    wait_for(bob.synced)
    bob.close()
    carol=Client(c)
    carol.request("join",code=invitation)
    wait_for(lambda:public_file(c)==expected,msg="late peer with both prior writers offline")
    assert not carol.events
    alice=Client(a)
    wait_for(lambda:public_file(a)==expected,msg="restarted original writer")
    print("ok  Offline edits, restarted relay, asynchronous catch-up, late join",flush=True)
    (c/"main.tex").rename(c/"study.tex")
    carol.request("flush")
    wait_for(lambda:(a/"study.tex").is_file() and not (a/"main.tex").is_file(),msg="external rename")
    assert next(f["id"] for f in alice.request("files")["files"] if f["path"]=="study.tex")==shared_id
    alice.request("pause")
    (c/"study.tex").write_text("Today. "+expected)
    carol.request("flush")
    wait_for(carol.synced)
    alice.request("resume")
    wait_for(lambda:(a/"study.tex").read_text()=="Today. "+expected)
    stmt=sqlite3.connect(db)
    records=stmt.execute("SELECT data FROM frames").fetchall()
    assert all(record[0][0] in [1,2] for record in records)
    for record, in records:
        for needle in (b"secret media bytes",b"main.tex",b"experiment.png",b"A writer",b"quiet."):
            assert needle not in record
    stmt.close()
    print("ok  Rename identity, persisted ciphertext, no cursor history on disk",flush=True)
    alice.request("disconnect")
    direct=alice.request("share",mode="device")["code"]
    dan=Client(d)
    dan.request("join",code=direct)
    wait_for(lambda:(d/"study.tex").read_text()==(a/"study.tex").read_text(),msg="no-server loopback sharing")
    (d/"study.tex").write_text("From guest.\n"+(d/"study.tex").read_text())
    dan.request("flush")
    wait_for(lambda:(a/"study.tex").read_text()==(d/"study.tex").read_text())
    print("ok  Direct host and guest exchange, both directions",flush=True)
    alice.request("pause")
    wait_for(lambda:not dan.request("status")["sync"]["online"],msg="host closes existing guest")
    alice.request("resume")
    wait_for(dan.synced,msg="guest reconnect")
    for _ in range(3):
        alice.request("pause")
        alice.request("resume")
    wait_for(alice.synced,msg="rapid listener restart")
    wait_for(dan.synced)
    print("ok  Active peer connections end when the host pauses and resume on the same port",flush=True)
    monitor=Path(alice.hello["state"])/"monitor.json"
    assert not monitor.exists()
    alice.request("background",enabled=True)
    assert monitor.exists(), monitor
    assert a.resolve()==Path(json.loads(monitor.read_text())["root"])
    assert direct not in monitor.read_text() and monitor.stat().st_mode & 0o077==0
    pid=alice.request("status")["pid"]
    alice.proc.stdin.close()
    alice.proc.wait(3)
    time.sleep(8.7)
    body="Independently updated.\n"+(a/"study.tex").read_text()
    (a/"study.tex").write_text(body)
    wait_for(lambda:(d/"study.tex").read_text()==body,msg="background projection without open editors")
    alice=Client(a)
    assert pid==alice.request("status")["pid"]
    run([EXE,"background",a,"off"],env=ENV,check=True,stdout=PIPE)
    wait_for(lambda:not monitor.exists())
    print("ok  Background service survives editor exit, shares disk edits and stops advertising when disabled",flush=True)
    dan.close()
    alice.close()
    carol.close()
    stop(r)

def plugin_and_hybrid(tmp):
    # The explicit loopback address prevents exposure to the LAN.
    a,b=tmp/"Plugin one",tmp/"Plugin two"
    a.mkdir(); b.mkdir()
    host=Client(a)
    created=host.request("create",seq=0,path="draft.md",text="A 🌐 study.")
    shared=created["id"]
    guest=Client(b)
    db=tmp/"dual.sqlite"
    server,addr=relay(db)
    code=host.request("share",mode="hybrid",url=addr,address="127.0.0.1")["code"]
    guest.request("join",code=code)
    def dual(client):
        links=client.request("status")["sync"]["links"]
        return len(links)==2 and all(link["synced"] for link in links)
    wait_for(lambda:dual(host) and dual(guest) and (b/"draft.md").exists(),msg="dual routes")
    version=guest.request("text",id=shared)
    marker=guest.request("mark",id=shared,start=2,end=4)
    for wrong,reason in [({"seq":-1,"start":1},"seq"),({"seq":version["seq"],"start":3},"UTF-16")]:
        try:guest.request("edit",id=shared,delete=0,text="bad",**wrong)
        except AssertionError as error:assert reason in str(error),str(error)
        else:raise AssertionError("Invalid change accepted")
    stop(server)
    wait_for(lambda:not guest.request("status")["sync"]["links"][0]["online"],msg="relay drop")
    changed=host.request("text",id=shared)
    host.request("edit",id=shared,seq=changed["seq"],start=0,delete=0,text="New. ")
    wait_for(lambda:guest.request("text",id=shared)["text"]=="New. A 🌐 study.",msg="direct failover")
    pos=guest.request("resolve",id=shared,a=marker["a"],b=marker["b"])
    assert (pos["start"],pos["end"])==(7,9)
    print("ok  JSON-only editor, guarded UTF-16 changes and cursor preservation during relay outage",flush=True)
    server,_=relay(db,addr.removeprefix("ws://"))
    wait_for(lambda:dual(host) and dual(guest),timeout=15,msg="relay recovers")
    host.request("pause")
    wait_for(lambda:not guest.request("status")["sync"]["links"][1]["online"],msg="direct route down")
    remote=guest.request("text",id=shared)
    s=guest.request("edit",id=shared,seq=remote["seq"],start=0,delete=0,text="Reviewed. ")
    seq=s["seq"]
    # More events than both the network window and the checkpoint interval.
    count=410
    t=time.monotonic()
    for _ in range(count):
        result=guest.request("edit",id=shared,seq=seq,start=0,delete=0,text="+")
        seq=result["seq"]
    guest.request("flush")
    print(f"ok  {count} journaled edits in {time.monotonic()-t:.2f} s",flush=True)
    wait_for(guest.synced)
    guest.close()
    host.request("resume")
    target="+"*count+"Reviewed. New. A 🌐 study."
    wait_for(lambda:(a/"draft.md").read_text()==target,timeout=22,msg="offline backlog over recovered relay")
    wait_for(lambda:dual(host),timeout=15,msg="restored routes")
    time.sleep(.2)
    restored=host.request("text",id=shared)
    assert restored["text"]==target,restored
    changed=host.request("rename",id=shared,seq=restored["seq"],path="notes/draft.md")
    host.request("flush")
    assert (a/"notes/draft.md").read_text()==target
    host.request("delete",id=shared,seq=changed["seq"])
    host.request("flush")
    assert not (a/"notes/draft.md").exists()
    host.close()
    stop(server)
    print("ok  Hybrid fallback in both directions, no duplicated edits after reconnect, rename and delete",flush=True)

if __name__=="__main__":
    with TemporaryDirectory(prefix="coset-loopback-") as directory:
        try:
            exercise(Path(directory))
            plugin_and_hybrid(Path(directory))
        finally:
            for client in clients.copy():
                try:client.close()
                except Exception:pass
            for proc in processes: stop(proc)
            for log in Path(directory).glob("db/Projects/*/agent.log"):
                if log.stat().st_size: print(log.read_text()[-1200:],file=sys.stderr)

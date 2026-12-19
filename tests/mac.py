"""Run the native UI with a fresh account and isolated service."""
from pathlib import Path
import os
import subprocess as sp
import tempfile
import sqlite3

root=Path(__file__).resolve().parents[1]
bundle=root/".build/Checks/Coset.app/Contents"
tool=bundle/"Helpers/coset"
app=bundle/"MacOS/Coset"
with tempfile.TemporaryDirectory(dir=root/".build",prefix="qa-service-") as directory, \
        tempfile.TemporaryDirectory(prefix="coset-outside-git-") as guest:
    store=Path(directory)/"service.sqlite"
    service=sp.Popen([tool,"relay","--store",store,"--port","0"],stdout=sp.PIPE,text=True)
    try:
        port=service.stdout.readline().strip().split(":")[-1].split("/")[0]
        if not port.isdecimal():
            raise RuntimeError("Run scripts/build.sh --tests first")
        key=b"".join(sp.check_output([tool,"issue-activation","--store",store]) for _ in range(2))
        env=dict(os.environ,COSET_TEST_PORT=port,COSET_QA_GUEST=guest)
        if "COSET_HOME" not in env:
            env["COSET_HOME"]=str(Path(directory)/"home")
        env.pop("COSET_TOOL",None)
        # The complete two-writer run includes recovery, tracked changes, PDF
        # exports and branch switching. QA.swift still times out each operation.
        result=sp.run([app,"--integration"],input=key,env=env,timeout=600)
        if result.returncode==0:
            with sqlite3.connect(store) as database:
                assert database.execute("SELECT COUNT(*) FROM activations").fetchone()[0]==0
                print("PASS  Server activation table empty after registration")
        raise SystemExit(result.returncode)
    finally:
        service.terminate()
        service.wait(timeout=8)

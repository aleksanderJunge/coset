#!/usr/bin/env python3
"""Check real Sparkle discovery, signing and automatic install in a disposable app."""
import functools
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import plistlib
import shutil
import subprocess as sp
import tempfile
import threading
import time
from urllib.parse import urlsplit
import uuid
import xml.etree.ElementTree as ET
import zipfile

root = Path(__file__).resolve().parents[1]
os.chdir(root)
os.umask(0o077)
sparkle = Path(sp.check_output(["scripts/sparkle.sh"], text=True).strip())
generator = sparkle/"bin/generate_appcast"


def plist(bundle):
    return bundle/"Contents/Info.plist"


class FixtureFeed(SimpleHTTPRequestHandler):
    def do_GET(self):
        self.server.requests.append(urlsplit(self.path).path)
        super().do_GET()

    def end_headers(self):
        self.send_header("Cache-Control", "no-store")
        super().end_headers()


def reject_modified_update(server, tmp, exe, current, file, changed, expect_archive):
    # Keep both files parseable and the same length. Only the signature should fail.
    original = file.read_bytes()
    assert len(changed) == len(original) and changed != original
    try:
        file.write_bytes(changed)
        if expect_archive:
            with zipfile.ZipFile(file) as package:
                assert package.testzip() is None
        else:
            ET.parse(file)
        server.requests.clear()
        result = sp.run([exe], cwd=tmp, stdout=sp.PIPE, stderr=sp.STDOUT, text=True, timeout=32)
        assert result.returncode == 2 and "Update failed" in result.stdout, result.stdout[-1500:]
        print(result.stdout[-500:], flush=True)
        assert "Staged" not in result.stdout
        assert "/appcast.xml" in server.requests
        assert ("/Fixture.zip" in server.requests) == expect_archive, server.requests
        assert plistlib.loads(plist(current).read_bytes())["CFBundleVersion"] == "1"
        print(f"PASS  Rejected modified {file.name} without staging an update", flush=True)
    finally:
        file.write_bytes(original)


def make_app(app, rev, executable, info):
    binary = app/"Contents/MacOS/UpdateHarness"
    binary.parent.mkdir(parents=True)
    shutil.copy2(executable, binary)
    sp.run(["ditto", sparkle/"Sparkle.framework",app/"Contents/Frameworks/Sparkle.framework"],check=True)
    values = dict(info,CFBundleVersion=str(rev),CFBundleShortVersionString=f"1.0.{rev}")
    plist(app).write_bytes(plistlib.dumps(values))
    sp.run(["codesign","-f","-s","-",app],check=True)
    sp.run(["codesign","--verify","--strict","--deep",app],check=True)
    return binary


def verify(tmp):
    # This directory and the entire test server only contain generated fixtures.
    public = tmp/"feed"
    public.mkdir()
    handler = functools.partial(FixtureFeed, directory=public)
    server = ThreadingHTTPServer(("127.0.0.1",0), handler)
    server.requests = []
    base = f"http://127.0.0.1:{server.server_port}/"
    threading.Thread(target=server.serve_forever,daemon=True).start()
    try:
        binary = tmp/"harness"
        sp.run(["swiftc","-parse-as-library","-swift-version","5","-module-cache-path",".build/modules",
                "-F",sparkle,"-framework","Sparkle","-Xlinker","-rpath","-Xlinker","@executable_path/../Frameworks",
                "mac/Coset/Updates.swift","tests/UpdateHarness.swift","-o",binary],check=True)
        secret = tmp/"fixture-key"
        pk = sp.check_output([binary,"--create-fixture",secret],env=dict(os.environ,DYLD_FRAMEWORK_PATH=str(sparkle)),text=True).strip()
        appid = "studio.coset.fixture.x"+uuid.uuid4().hex
        info = plistlib.loads((root/"mac/Info.plist").read_bytes())
        for key in ["CFBundleDocumentTypes","CFBundleURLTypes","CFBundleIconFile"]:
            info.pop(key,None)
        info.update(CFBundleName="Coset Update Test",CFBundleDisplayName="Coset Update Test",
                    CFBundleIdentifier=appid,CFBundleExecutable="UpdateHarness",SUPublicEDKey=pk,
                    SUFeedURL=base+"appcast.xml",NSAppTransportSecurity={"NSAllowsLocalNetworking":True})
        current, future = tmp/"A/Coset Test.app",tmp/"B/Coset Test.app"
        exe = make_app(current,1,binary,info)
        make_app(future,2,binary,info)
        archive = public/"Fixture.zip"
        sp.run(["ditto","-c","-k","--keepParent",future,archive],check=True)
        sp.run([generator,"--ed-key-file",secret,"--maximum-deltas","0","--download-url-prefix",base,public],check=True)
        assert appid in (public/"appcast.xml").read_text()
        feed = public/"appcast.xml"
        modified = feed.read_bytes().replace(b"<title>1.0.2</title>", b"<title>1.0.3</title>", 1)
        reject_modified_update(server, tmp, exe, current, feed, modified, False)
        damaged = bytearray(archive.read_bytes())
        assert damaged[:4] == b"PK\x03\x04"
        damaged[10] ^= 1  # Local header modification time, outside the compressed data.
        reject_modified_update(server, tmp, exe, current, archive, damaged, True)
        result=sp.run([exe],cwd=tmp,stdout=sp.PIPE,stderr=sp.STDOUT,text=True,timeout=32)
        print(result.stdout[-1500:],flush=True)
        assert result.returncode==0
        assert "Announced 1.0.2" in result.stdout and "Staged 1.0.2" in result.stdout
        assert "Closing after simulated editor flush" in result.stdout
        for _ in range(125):
            if plist(current).exists() and plistlib.loads(plist(current).read_bytes())["CFBundleVersion"]=="2":
                sp.run(["codesign","--verify","--strict","--deep",current],check=True)
                print("PASS  Signed appcast, announcement, automatic download, installation on normal quit")
                return
            time.sleep(.12)
        raise AssertionError("The previous app was not replaced on exit")
    finally:
        server.shutdown()
        server.server_close()


# A checkout under Documents would make a fresh test application request
# access to the user's files when Sparkle swaps the two generated bundles.
with tempfile.TemporaryDirectory(prefix="coset-updater-") as directory:
    verify(Path(directory))

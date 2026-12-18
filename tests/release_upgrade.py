#!/usr/bin/env python3
"""Exercise two automatic upgrades with complete ad hoc Mac preview builds.

Usage: python3 tests/release_upgrade.py dist/0.6.0 .build/Release/Coset.app
Requires an older signed release archive and a newer, trusted local release build.
Only test copies are launched, under a unique bundle ID, with a disposable key.
"""
import argparse
from contextlib import closing
import fcntl
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
from pathlib import Path
import plistlib
import sqlite3
import subprocess as sp
import tempfile
import threading
import time
from urllib.parse import urlsplit
import uuid
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
NS = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
APP = "Coset Update Test.app"
ZIP = "Coset-macOS.zip"
INFO = "Contents/Info.plist"
EXE = "Contents/MacOS/Coset"


def run(*args, **kwargs):
    sp.run(args, check=True, **kwargs)


def info(app):
    return plistlib.loads((app / INFO).read_bytes())


def check_app(app):
    run("codesign", "--verify", "--deep", "--strict", "--all-architectures", app)
    run("lipo", app / EXE, "-verify_arch", "arm64", "x86_64")


def verify_archive(verifier, pin, folder):
    item, = ET.parse(folder / "appcast.xml").findall("./channel/item")
    enclosure = item.find("enclosure")
    assert int(enclosure.attrib["length"]) == (folder / ZIP).stat().st_size
    run(verifier, pin, folder, enclosure.attrib[NS + "edSignature"])
    return item.findtext(NS + "version"), item.findtext(NS + "shortVersionString")


def version(app):
    values = info(app)
    return values["CFBundleVersion"], values["CFBundleShortVersionString"]


def fixture(source, folder, settings, synthetic=False):
    app = folder / APP
    run("ditto", source, app)
    values = info(app)
    for field in ("CFBundleDocumentTypes", "CFBundleURLTypes"):
        values.pop(field, None)
    values.update(settings)
    if synthetic:
        build, name = version(source)
        prefix, patch = name.rsplit(".", 1)
        values.update(CFBundleVersion=str(int(build) + 1), CFBundleShortVersionString=f"{prefix}.{int(patch) + 1}")
    (app / INFO).write_bytes(plistlib.dumps(values))
    run("codesign", "--force", "--sign", "-", app)
    check_app(app)
    run("scripts/check-worker.sh", source / EXE, app / EXE, folder / "compare")
    return app


def contents(app):
    return {f.relative_to(app): sha256(f.read_bytes()).digest() for f in app.rglob("*") if f.is_file()}


class Feed(BaseHTTPRequestHandler):
    """Serve only two named files. The temporary signing key is never served."""
    def do_GET(self):
        path = urlsplit(self.path).path
        if path not in self.server.files:
            self.send_error(404)
            return
        file, served = self.server.files[path]
        body = file.read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", "application/xml" if file.suffix == ".xml" else "application/zip")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
        served.set()

    def log_message(self, *args):
        pass


def wait_for(predicate, failure, timeout=25):
    deadline = time.monotonic() + timeout
    while not predicate():
        if time.monotonic() > deadline:
            raise TimeoutError(failure)
        time.sleep(0.1)


def project_running(root):
    # The local service exclusively locks this file until its final checkpoint.
    locks = list((root / "Home/Support/Projects").glob("*/agent.lock"))
    if not locks:
        return False
    lock, = locks
    with lock.open("rb") as handle:
        try:
            fcntl.flock(handle, fcntl.LOCK_SH | fcntl.LOCK_NB)
        except BlockingIOError:
            return True
    return False


def launch(root, identifier, server, folder, update):
    request, download = threading.Event(), threading.Event()
    server.files = {"/appcast.xml": (folder / "appcast.xml", request),
                    f"/{folder.name}/{ZIP}": (folder / ZIP, download)}
    quit_file = root / "quit"
    quit_file.unlink(missing_ok=True)
    pilot = sp.Popen([root / "pilot", root, identifier], cwd=root)
    try:
        wait_for(lambda: request.is_set() or pilot.poll() is not None, "No launch check")
        assert request.is_set(), "Coset did not check the local feed"
        if update:
            wait_for(lambda: download.is_set() or pilot.poll() is not None, "No automatic download")
            assert download.is_set()
        # Sparkle stages the update asynchronously. Installation is checked on disk after quit.
        time.sleep(5)
        assert pilot.poll() is None
        assert download.is_set() == update
        assert project_running(root), "The sample project's local service did not start"
    finally:
        quit_file.touch()
        assert pilot.wait(timeout=30) == 0, "Test app failed to quit normally"


def trial(tmp, previous, candidate, server):
    sparkle = Path(sp.check_output(["scripts/sparkle.sh"], text=True).strip())
    verifier = tmp / "verify-update"
    run("swiftc", "-module-cache-path", ".build/modules", "scripts/verify-update.swift", "-o", verifier)
    run("swiftc", "-parse-as-library", "-swift-version", "5", "-module-cache-path", ".build/modules",
        "tests/UpgradePilot.swift", "-o", tmp / "pilot")
    old_version = verify_archive(verifier, "mac/Info.plist", previous)
    run("ditto", "-x", "-k", previous / ZIP, tmp / "previous")
    old = tmp / "previous/Coset.app"
    assert version(old) == old_version and int(version(candidate)[0]) > int(old_version[0])
    pinned = plistlib.loads((ROOT / "mac/Info.plist").read_bytes())
    for source in (old, candidate):
        check_app(source)
        signature = sp.check_output(["codesign", "-dv", source], stderr=sp.STDOUT, text=True)
        assert "Signature=adhoc" in signature, "This trial is for ad hoc previews"
        original = info(source)
        for key in ("CFBundleIdentifier", "SUFeedURL", "SUPublicEDKey", "SURequireSignedFeed",
                    "SURequireFeedBundleIdentifier", "SUVerifyUpdateBeforeExtraction",
                    "SUEnableAutomaticChecks", "SUAutomaticallyUpdate", "SUAllowsAutomaticUpdates"):
            assert original[key] == pinned[key] and original[key], key

    (tmp / "Home").mkdir()
    base = f"http://127.0.0.1:{server.server_port}/"
    public = sp.check_output([tmp / "pilot", tmp, "--key"], text=True).strip()
    identifier = "studio.coset.upgrade.x" + uuid.uuid4().hex
    settings = dict(CFBundleIdentifier=identifier, CFBundleName=APP[:-4], CFBundleDisplayName=APP[:-4],
                    SUPublicEDKey=public, SUFeedURL=base + "appcast.xml",
                    NSAppTransportSecurity={"NSAllowsLocalNetworking": True})
    current = fixture(old, tmp / "Installed", settings)
    paper = tmp / "Home/Support/Examples/Cosets and Index"
    run("ditto", current / "Contents/Resources/Example", paper)
    with (paper / "main.tex").open("ab") as stream:
        stream.write(b"\n% This local comment must survive both updates.\n")
    documents = contents(paper)
    for index in (1, 2):
        target = fixture(candidate, tmp / f"target{index}", settings, synthetic=index == 2)
        expected = contents(target)
        build, name = version(target)
        folder = tmp / f"build{build}"
        folder.mkdir()
        run("ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", target, folder / ZIP)
        run(sparkle / "bin/generate_appcast", "--ed-key-file", tmp / "fixture-key", "--maximum-deltas",
            "0", "--download-url-prefix", base + folder.name + "/", folder)
        assert verify_archive(verifier, current / INFO, folder) == version(target)
        print(f"Testing {version(current)[1]} → {name}", flush=True)
        launch(tmp, identifier, server, folder, update=True)
        wait_for(lambda: (current / INFO).exists() and version(current) == (build, name),
                 "Sparkle did not install the staged app on quit")
        check_app(current)
        assert contents(current) == expected, "Installed application differs from the signed candidate"
        assert documents.items() <= contents(paper).items(), "The paper changed during the upgrade"
        print(f"PASS  Installed {name} on quit. Bundle and sample files match.", flush=True)

    launch(tmp, identifier, server, folder, update=False)
    wait_for(lambda: not project_running(tmp), "The sample project's service did not finish")
    assert documents.items() <= contents(paper).items() and contents(current) == expected
    database, = (tmp / "Home/Support/Projects").glob("*/replica.sqlite")
    with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as db:
        assert db.execute("PRAGMA integrity_check").fetchall() == [("ok",)]
        assert db.execute("SELECT COUNT(*) FROM events").fetchone()[0] > 0
    print("PASS  Current build reopened, checked for updates and did not download again.")
    print("PASS  Sample paper preserved. The local project database closed cleanly and passed integrity checks.")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run without -O so all checks are active.")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("previous", type=Path)
    parser.add_argument("candidate", type=Path)
    args = parser.parse_args()
    saved, app = args.previous.resolve(), args.candidate.resolve()
    os.chdir(ROOT)
    os.umask(0o077)
    with tempfile.TemporaryDirectory(prefix="coset-upgrade-") as directory:
        with ThreadingHTTPServer(("127.0.0.1", 0), Feed) as server:
            server.files = {}
            threading.Thread(target=server.serve_forever, daemon=True).start()
            try:
                trial(Path(directory).resolve(), saved, app, server)
            finally:
                server.shutdown()

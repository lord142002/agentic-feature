"""Fetch and verify the pinned macOS Vosk binary and small English model."""
import hashlib
from pathlib import Path
import subprocess
import sys
import zipfile

build = Path(__file__).resolve().parents[2] / ".build"
wheel = build / "voice-wheels/vosk-0.3.44-py3-none-macosx_10_6_universal2.whl"
archive = build / "vosk-small.zip"
if not wheel.exists():
    subprocess.run([sys.executable, "-m", "pip", "download", "--only-binary=:all:", "--no-deps",
                    "vosk==0.3.44", "-d", wheel.parent], check=True)
if not archive.exists():
    subprocess.run(["curl", "-fL", "--retry", "2", "https://alphacephei.com/vosk/models/vosk-model-small-en-us-0.15.zip",
                    "-o", archive], check=True)
for path, digest in [(wheel, "029d0b3d6a5cff874c575b8a5814a4cccfb37608cff52e846c02a8c67a882801"),
                     (archive, "30f26242c4eb449f948e42cb302dd7a686cb29a3423a8367f99ff41780942498")]:
    if hashlib.sha256(path.read_bytes()).hexdigest() != digest:
        raise SystemExit(f"Checksum mismatch for {path.name}")
resources = Path(sys.argv[1])
with zipfile.ZipFile(wheel) as package:
    (resources / "libvosk.dyld").write_bytes(package.read("vosk/libvosk.dyld"))
with zipfile.ZipFile(archive) as model:
    model.extractall(resources)

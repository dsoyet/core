import hashlib
import json
import re
import subprocess
import time
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor

cfg = json.loads(Path("config/m5.json").read_text())
root = Path("dist/m5")
dest = root / "UUPs"
dest.mkdir(parents=True, exist_ok=True)


def valid(path, digest):
    if not path.is_file():
        return False
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest() == digest


def fetch(item):
    path, url, digest = item
    if valid(path, digest):
        return
    part = path.with_suffix(path.suffix + ".part")
    subprocess.run(["curl.exe", "-q", "-fsS", "--retry", "3", "--speed-limit", "1000",
                    "--speed-time", "60", "-o", part, url], check=True)
    if not valid(part, digest):
        raise ValueError(f"SHA256 mismatch for {path.name}")
    part.replace(path)


fetch((root / "v.7z", f"https://uupdump.net/misc/uup-converter-wimlib-{cfg['converter']}.7z", cfg["sha256"]))
files = {}
for group, lang, edition in [("get", cfg["lang"], cfg["edition"]), ("apps", "neutral", "app")]:
    url = f"https://api.uupdump.net/get.php?id={cfg['id']}&lang={lang}&edition={edition}"
    cache = root / (group + ".json")
    if not cache.exists() or time.time() - cache.stat().st_mtime > 600:
        raw = subprocess.check_output(["curl.exe", "-q", "-fsS", "--retry", "3", url])
        cache.write_bytes(raw)
    data = json.loads(cache.read_bytes())["response"]
    if data["build"] != cfg["build"] or data["arch"] != cfg["arch"] or not data["files"]:
        raise ValueError(group)
    for name, f in data["files"].items():
        if not re.fullmatch(r"[a-zA-Z0-9_~-][a-zA-Z0-9_.~-]*", name) or not re.fullmatch(
                r"https?://tlu\.dl\.delivery\.mp\.microsoft\.com/\S+", f["url"]):
            raise ValueError(name)
        if files.setdefault(name, f)["sha256"] != f["sha256"]:
            raise ValueError(name)

manifest = {k: [v["sha256"], int(v["size"])] for k, v in files.items()}
lock = json.dumps(manifest, sort_keys=True).encode()
fingerprint = hashlib.sha256(lock).hexdigest()
print(len(files), fingerprint, flush=True)
if fingerprint != cfg.get("manifest"):
    raise ValueError("Unexpected UUP inventory")
(root / "inputs.json").write_bytes(lock)
jobs = [(dest / name, f["url"], f["sha256"]) for name, f in files.items()]
with ThreadPoolExecutor(12) as pool:
    for _ in pool.map(fetch, jobs):
        pass


# /// script
# requires-python = ">=3.13,<3.14"
# dependencies = ["dissect.hypervisor==3.21", "dissect.ntfs==3.16", "dissect.volume==3.18"]
# ///
"""Read-only V1 and V2 QCOW2 allocation accounting. Run against stopped, archived images."""

import json
import subprocess
import sys
from bisect import bisect_right
from collections import Counter, defaultdict
from hashlib import file_digest
from pathlib import Path
from tempfile import TemporaryDirectory
from xml.etree import ElementTree

from dissect.hypervisor.disk.qcow2 import QCow2
from dissect.ntfs import NTFS
from dissect.volume.disk import Disk

IMG = r"C:\ProgramData\Scoop\global\apps\qemu\11.2.0\qemu-img.exe"
OUT = Path("dist/v26")
OUT.mkdir(parents=True, exist_ok=True)
DIST = Path(sys.argv[1] if len(sys.argv) > 1 else "dist").resolve()


def read(path):
    return json.loads(Path(path).read_text(encoding="utf-8-sig"))


def archive(cab):
    rows = subprocess.check_output(
        ["7z", "l", "-sccUTF-8", "-ba", "-slt", cab], encoding="utf-8"
    )
    return [
        line[7:].lower() for line in rows.splitlines() if line.startswith("Path = ")
    ]


def inventory(packages):
    config = read("config/validation-os/profile.json")
    iso = Path(config["iso"])
    with iso.open("rb") as f:
        if file_digest(f, "sha256").hexdigest().upper() != config["sha256"]:
            raise ValueError("Validation OS media mismatch")
    cabs = Counter()
    components = defaultdict(set)
    modules = defaultdict(list)
    providers = []
    updates = {}
    with TemporaryDirectory() as tmp:
        subprocess.run(
            ["7z", "x", "-bd", "-bso0", f"-o{tmp}", iso, r"cabs\*.cab", "-r"],
            check=True,
        )
        files = list(Path(tmp).rglob("*.cab"))
        for cab in sorted(files):
            names = archive(cab)
            if any(n.split("\\")[-1] in {"seclogon.dll", "logonui.exe"} for n in names):
                providers.append(cab.name)
            if cab.stem.lower() not in packages:
                continue
            name = (
                cab.stem.removeprefix("Microsoft-WinVOS-")
                .removesuffix("-Package")
                .removesuffix("-WOW64")
            )
            cabs[name] += 1
            if cab.parent.name.lower() == "neutral" and "-WOW64-" not in cab.name:
                xml = subprocess.check_output(["7z", "e", "-so", cab, "update.mum"])
                updates[name] = [
                    e.get("name")
                    for e in ElementTree.fromstring(xml).findall(
                        ".//{*}update/{*}package/{*}assemblyIdentity"
                    )
                ]
            for path in names:
                if "\\" in path or path.endswith(".manifest"):
                    components[path.split("\\")[0].removesuffix(".manifest")].add(
                        "cab." + name
                    )
                if path.endswith((".sys", ".dll", ".exe", ".ttf", ".ttc")):
                    modules[name].append(path.split("\\")[-1])
    if sum(cabs.values()) != len(packages):
        raise ValueError(f"Wrong CAB set: {cabs}")
    stats = {
        k: {
            "archives": v,
            "updates": updates[k],
            "payload": Counter(n.rsplit(".", 1)[1] for n in modules[k]),
        }
        for k, v in cabs.items()
    }
    (OUT / "cab-files.json").write_text(json.dumps(modules, indent=2))
    return components, {
        "cabs": stats,
        "scanned": len(files),
        "logonProviders": providers,
    }


def category(paths, components, driver):
    if any(path.startswith("$") for path in paths):
        return "ntfsMetadata"
    owners = set()
    for path in paths:
        if path.startswith("windows\\winsxs\\"):
            part = path.split("\\")[2]
            if part == "manifests":
                part = path.split("\\")[-1].removesuffix(".manifest")
            owners.update(components.get(part, ()))
        if path.split("\\")[-1] in driver:
            return "venera"
        if path.startswith("core\\apps\\"):
            return "app." + path.split("\\")[2]
        if path.startswith("core\\shell\\"):
            return "app.shell"
        if path == "core\\nu.exe":
            return "app.nu"
        if path.startswith("core\\"):
            return "coreOther"
        if path in ("pagefile.sys", "swapfile.sys"):
            return "paging"
    if len(owners) == 1:
        return owners.pop()
    return "sharedComponents" if owners else "otherSystem"


def image(path, backing, components, driver):
    # Opening file handles explicitly prevents implicit backing file discovery.
    info = read_image("info", path)
    if backing and Path(info["full-backing-filename"]).resolve() != backing[0]:
        raise ValueError("Unexpected backing file")
    guest = QCow2(path.open("rb"), backing_file=backing[1] if backing else None).open()
    part = Disk(guest).partitions[-1]
    ntfs = NTFS(part.open())
    unit = ntfs.cluster_size
    mapped = {}
    other = 0
    for span in read_image("map", path):
        if span["depth"] != 0 or not span["data"]:
            continue
        start = span["start"]
        end = start + span["length"]
        if span["compressed"]:
            raise ValueError("Compressed QCOW2 is unsupported")
        lo, hi = max(start, part.offset), min(end, part.offset + part.size)
        other += span["length"] - max(0, hi - lo)
        if hi > lo:
            mapped[lo] = hi
    starts = sorted(mapped)
    totals = Counter(nonNTFS=other)
    totals["qcowOverhead"] = (
        info["actual-size"] - other - sum(b - a for a, b in mapped.items())
    )
    previous = 0
    runs = []
    for rec in ntfs.mft.segments():
        if not rec.header.Flags & 1 or rec.header.BaseFileRecordSegment.SequenceNumber:
            continue
        paths = [p.lower() for p in rec.full_paths(ignore_dos=True)]
        for attrs in rec.attributes.values():
            for attr in attrs:
                header = attr.header
                if header.resident:
                    continue
                key = "ntfsMetadata"
                if rec.segment >= 24 and header.type.name == "DATA":
                    key = category(paths, components, driver)
                for lcn, count in header.dataruns():
                    if lcn is not None:
                        begin = part.offset + lcn * unit
                        runs.append((begin, begin + count * unit, key))
    for begin, end, key in sorted(runs):
        if begin < previous:
            raise ValueError("Overlapping allocated NTFS extents")
        previous = end
        idx = max(0, bisect_right(starts, begin) - 1)
        while idx < len(starts) and starts[idx] < end:
            start = starts[idx]
            size = min(end, mapped[start]) - max(begin, start)
            if size > 0:
                totals[key] += size
            idx += 1
    totals["unassignedNTFS"] = info["actual-size"] - totals.total()
    if min(totals.values()) < 0:
        raise ValueError("Negative residual")
    return (path, guest), {
        "bytes": info["actual-size"],
        "attribution": dict(sorted(totals.items())),
    }


def read_image(operation, file):
    return json.loads(
        subprocess.check_output([IMG, operation, "-f", "qcow2", "--output=json", file])
    )


v1 = "35336652e69948f6b59ad5b950793c6d"
v2 = "1eb74a3c22804195af68087c25d4ba4b"
base1 = DIST / "v1" / f"build-{v1}"
base2 = DIST / "v2" / f"build-{v2}"
power1 = DIST / "v1/power" / base1.name / "7a44cca473e74393ad9192f348d7c23e"
power2 = DIST / "v2/test" / base2.name / "8a069ba409814bb0bdd7c6ff8df464c4"
driver = {e["name"].lower() for e in read("config/v2/driver.json")}
packages = [
    p.split("~")[0].lower()
    for p in read(base2 / "build.json")["packages"]
    if p.startswith("Microsoft-WinVOS-")
]
components, result = inventory(packages)
for stage, base, power in (("v1", base1, power1), ("v2", base2, power2)):
    build = read(base / "build.json")
    audit = read(power / "audit.json")
    counts = read(power / "power.json")["counts"]
    guest, allocation = image(base / "base.qcow2", None, components, driver)
    result[stage] = {
        "build": build["id"],
        "run": power.name,
        "wimBytes": build["customBytes"],
        "drivers": build["driverCount"],
        "dlls": counts["dlls"],
        "services": sorted(audit["activeServices"]),
        "processes": Counter(p["name"] for p in audit["processes"]),
        "base": allocation,
    }
parent = read(power2 / "power.json")["parent"]
guest, install = image(base2 / parent / "run.qcow2", guest, components, driver)
result["v2"].update(
    parent=parent,
    provisioned=install,
    seedBytes=read_image("info", DIST / "v2/seed.qcow2")["actual-size"],
    powerDataBytes=read_image("info", power2 / "data.qcow2")["actual-size"],
)
_, result["v2"]["powerWrites"] = image(power2 / "run.qcow2", guest, components, driver)
(OUT / "storage.json").write_text(json.dumps(result, indent=2) + "\n")
print(OUT / "storage.json")

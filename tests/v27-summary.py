"""uv run --no-project python tests/v27-summary.py RUN_DIR [METER.jsonl]

Use --soak SOAK_DIR after the native lab has exited.
Use --trace TRACE or --meter METER.jsonl for individual lifecycle logs.
Use --power RUN_DIR for Windows power.json or Linux power result.json.
Frame timing describes guest call returns or host completions after the submit
fence, including idle gaps. Neither is display latency. P95 uses nearest rank.
Meter ranges are [min,max]. CPU percent uses one logical processor as 100.
"""

import json
import math
import re
import statistics
import sys
from collections import Counter, defaultdict
from datetime import datetime
from itertools import pairwise
from pathlib import Path


def lines(path):
    with path.open(encoding="utf-8-sig") as stream:
        yield from stream


def span(items):
    values = [x for x in items if x is not None]
    return [min(values), max(values)] if values else None


def distribution(items):
    values = sorted(items)
    if not values:
        return None
    return {
        "median": statistics.median(values),
        "p95": values[math.ceil(len(values) * 0.95) - 1],
    }


def timing(times):
    gaps = [b - a for a, b in pairwise(times)]
    if gaps and min(gaps) < 0:
        raise ValueError("Frame clock moved backwards")
    return {
        "count": len(times),
        "intervalUs": distribution(gaps),
        "rateHz": round(1e6 * len(gaps) / sum(gaps), 3) if sum(gaps) else None,
    }


def guest(path):
    rows = [
        m.groups()
        for line in lines(path)
        if (m := re.match(r"elapsed_us=(\d+) present_us=(\d+)", line))
    ]
    return {
        **timing([int(x) for x, _ in rows]),
        "firstReturnUs": int(rows[0][0]) if rows else None,
        "presentUs": distribution(int(y) for _, y in rows),
    }


def balance(events, start):
    if not events:
        return None
    delta = Counter()
    stats = Counter()
    for action, key in events:
        if not int(key, 16):
            stats["null"] += 1
            continue
        stats[action] += 1
        delta[key] += 1 if action == start else -1
    return {
        **stats,
        "unmatchedStarts": (+delta).total(),
        "unmatchedEnds": (-delta).total(),
    }


def host(path):
    frames = defaultdict(list)
    actions = defaultdict(list)
    commands = Counter()
    pending = Counter()
    blobs, sizes = {}, Counter()
    blob_bytes = peak_bytes = peak_count = blob_unref = reused = 0
    requests = responses = missing = 0
    for line in lines(path):
        if line.startswith("win32_vk_frame "):
            _, source, *fields = line.split()
            frames[source].append(
                {k: int(v) for k, v in (f.split("=") for f in fields)}
            )
        elif line.startswith(
            (
                "win32_vk_buffer ",
                "win32_vk_context ",
                "virtio_gpu_cmd_ctx_create ",
                "virtio_gpu_cmd_ctx_destroy ",
            )
        ):
            event, action, key, *_ = line.split()
            if event.startswith("virtio_gpu"):
                event, action = event.rsplit("_", 1)
            actions[event].append((action, key.rstrip(",")))
        elif line.startswith(("virtio_gpu_fence_ctrl ", "virtio_gpu_fence_resp ")):
            event, _, key, *_ = line.split()
            key = key.rstrip(",")
            if event.endswith("_ctrl"):
                requests += 1
                pending[key] += 1
            else:
                responses += 1
                if not pending[key]:
                    missing += 1
                else:
                    pending[key] -= 1
                    if not pending[key]:
                        del pending[key]
        elif line.startswith("virtio_gpu_cmd_"):
            op = line.split()[0].removeprefix("virtio_gpu_cmd_")
            commands[op] += 1
            if op == "res_create_blob":
                _, _, key, _, size = line.split()
                key, size = key.rstrip(","), int(size)
                sizes[size] += 1
                if key in blobs:
                    reused += 1
                    blob_bytes -= blobs[key]
                blobs[key] = size
                blob_bytes += size
                peak_bytes = max(peak_bytes, blob_bytes)
                peak_count = max(peak_count, len(blobs))
            elif op == "res_unref":
                key = line.split()[2].rstrip(",")
                if key in blobs:
                    blob_bytes -= blobs.pop(key)
                    blob_unref += 1
    summary = {}
    for source, rows in frames.items():
        success = [row for row in rows if row["status"] == 0]
        summary[source] = {
            "status": Counter(r["status"] for r in rows),
            **timing([r["end_us"] for r in success]),
            **{
                key + "Us": distribution(r[key] for r in success)
                for key in ("prepare", "submit", "present", "wait")
            },
        }
    return {
        "successBySource": summary or None,
        "fences": {
            "requests": requests, "responses": responses,
            "pending": pending.total(), "unmatchedResponses": missing,
        } if requests or responses else None,
        "bufferEvents": balance(actions["win32_vk_buffer"], "retain"),
        "wglEvents": balance(actions["win32_vk_context"], "create"),
        "guestContextCommands": balance(actions["virtio_gpu_cmd_ctx"], "create"),
        "setScanoutBlobCommands": commands.get("set_scanout_blob"),
        "flushCommands": commands.get("res_flush"),
        "guestBlobCommands": {
            "create": sizes.total(), "unref": blob_unref, "reuseBeforeUnref": reused,
            "outstanding": len(blobs), "bytes": blob_bytes,
            "peak": peak_count, "peakBytes": peak_bytes,
            "mostFrequentSizes": sizes.most_common(8),
        } if sizes else None,
    }


def meter(path, pid):
    records = [json.loads(line) for line in lines(path) if line.strip()]
    if not records or any(r["pid"] != pid for r in records):
        raise ValueError("Wrong meter PID or empty log")
    rows = [r for r in records if "exitCode" not in r]
    cpu = [r["cpuPercent"] for r in rows if r["cpuPercent"] is not None]
    handles = [r["handleTypes"] for r in rows if r["handleTypes"] is not None]
    windows = [r["windows"] for r in rows if r["windows"] is not None]
    sdl = [r["sdlModules"] for r in rows if r["sdlModules"] is not None]
    gpu = defaultdict(list)
    for row in rows:
        for a in row["adapters"]:
            if a and "luid" in a:
                gpu[a["vendor"] + "-" + a["luid"]].append(a)
    return {
        "pid": pid,
        "samples": len(rows),
        "exitCode": records[-1].get("exitCode"),
        **{
            key: span(r.get(key) for r in rows)
            for key in ("ageMs", "workingSetBytes", "privateBytes", "modules")
        },
        "cpuPercent": {
            "samples": len(cpu),
            "mean": round(statistics.fmean(cpu), 3),
            "peak": max(cpu),
        }
        if cpu
        else None,
        "handleSamples": len(handles),
        "handles": span(sum(h.values()) for h in handles),
        "handleTypes": {
            key: span(h.get(key, 0) for h in handles)
            for key in sorted(set().union(*handles))
        },
        "windowSamples": len(windows),
        "visible": span(map(len, windows)),
        "hwnds": sorted({w["class"] + "-" + w["hwnd"] for ws in windows for w in ws}),
        "clientSizes": sorted(
            {f"{w['width']}x{w['height']}" for ws in windows for w in ws}
        ),
        "moduleSamples": len(sdl),
        "sdlModules": sorted(set().union(*sdl)) if sdl else None,
        "gpu": {
            key: {
                "samples": len(values),
                **{
                    group: {
                        metric: span(a[group][metric] for a in values)
                        for metric in ("committedBytes", "usageBytes", "allocations")
                    }
                    for group in ("local", "nonlocal")
                },
            }
            for key, values in gpu.items()
        },
    }


def match_sample(samples, age):
    # Never substitute a distant or missing measurement for a checkpoint.
    row = min(samples, key=lambda r: abs(r["ageMs"] - age), default=None)
    if not row or abs(row["ageMs"] - age) > 1000:
        return None
    return {
        "deltaMs": round(row["ageMs"] - age, 2),
        "handles": row["handles"], "files": row["handleTypes"].get("File"),
        "committedBytes": {
            a["vendor"]: [a["local"]["committedBytes"], a["nonlocal"]["committedBytes"]]
            for a in row["adapters"] if "local" in a
        },
    }


def checkpoint_rows(path):
    return [r for line in lines(path) if line.strip() and (r := json.loads(line)).get("handleTypes")]


def commitment_changes(path):
    """Large per-process KMT steps, including the decline during shutdown."""
    previous = {}
    points = []
    for line in lines(path):
        row = json.loads(line)
        for gpu in row.get("adapters", ()):
            if not gpu or "luid" not in gpu:
                continue
            key = gpu["vendor"] + "-" + gpu["luid"]
            local, other = gpu["local"], gpu["nonlocal"]
            now = local["committedBytes"], other["committedBytes"]
            if key in previous and any(abs(a - b) >= 32 << 20 for a, b in zip(previous[key], now)):
                points.append({
                    "ageMs": row["ageMs"], "adapter": key,
                    "local": [now[0], local["allocations"]],
                    "nonlocal": [now[1], other["allocations"]],
                    "privateBytes": row["privateBytes"],
                })
            previous[key] = now
    return points


def allocations(directory, report):
    """Separate guest driver pools, renderer VkDeviceMemory and WDDM counters."""
    guest = directory / "memory.jsonl"
    if guest.is_file():
        groups = defaultdict(list)
        for line in lines(guest):
            rec = json.loads(line)
            if rec["type"] == "sample":
                groups[(rec["pid"], rec["api"])].append(rec)
        report["driverMemory"] = [{
            "pid": pid, "api": api,
            "browserGPU": pid == report.get("gpu", {}).get("pid"),
            "events": stream[-1]["samples"],
            "range": {k: span(r[k] for r in stream) for k in ("total", "allocated", "used")},
            "snapshots": [[r["elapsedMs"], r["total"], r["allocated"], r["used"]] for r in stream],
        } for (pid, api), stream in groups.items()]
    if not report.get("diagnostics"):
        return
    # There can be multiple devices on one context and IDs can be recycled.
    active = {}
    devices = report["rendererMemory"] = []
    for line in lines(directory.parent / "qemu.err"):
        if "vkr-memory {" not in line:
            continue
        rec = json.loads(line.split("vkr-memory ", 1)[1])
        key = rec["ctx"], rec["id"]
        if rec["event"] == "create" or key not in active:
            device = {k: rec[k] for k in ("ctx", "id", "vendor", "device", "immediate")}
            device["startTickMs"] = rec["tickMs"] - rec["ageMs"]
            device["snapshots"] = []
            active[key] = device
            devices.append(device)
        device = active[key]
        device["last"] = rec
        points = device["snapshots"]
        if not points or rec["ageMs"] - points[-1][0] >= 15000:
            points.append([rec[k] for k in ("ageMs", "liveBytes", "deviceLocalLiveBytes",
                                             "importLiveBytes", "deferredPeak", "allocs", "frees")])


def soak(directory):
    report = json.loads((directory / "soak.json").read_text(encoding="utf-8-sig"))
    pid = report["qemu"]
    for window in report.get("windows", []):
        window.pop("session", None)
    path = directory.parent / f"meter-{pid}.jsonl"
    report["meter"] = meter(path, pid)
    report["commitmentChanges"] = commitment_changes(path)
    samples = checkpoint_rows(path)
    points = report["measurements"] = []
    diagnostics = directory / "cdp.jsonl"
    if diagnostics.exists():
        report["startupAndSlowCalls"] = [json.loads(line) for line in lines(diagnostics)]
    path = directory / "samples.jsonl"
    for line in lines(path) if path.exists() else ():
        row = json.loads(line)
        point = {
            "elapsedMs": row["elapsedMs"], "pairs": Counter(row["hostRGB"]),
            "frames": [v["frames"] for v in row["guest"]],
            "gpuPid": row.get("gpu", {}).get("pid"),
            "engine3dPeakPercent": max(
                (e["percent"] for e in row.get("engines", [])
                 if e["engine"].startswith(f"pid_{pid}_") and e["engine"].lower().endswith("_engtype_3d")),
                default=None,
            ),
        }
        if "qemuAgeMs" in row:
            point["host"] = match_sample(samples, row["qemuAgeMs"])
        points.append(point)
    if report["passed"] and len(points) != report["checkpoints"]:
        raise ValueError("Incomplete soak samples")
    allocations(directory, report)
    report["trace"] = host(directory.parent / "scanout.trace")
    return report


def lifecycle(run):
    """Summarize either OS without including SSH details, profile data or logs."""
    windows = (run / "power.json").is_file()
    report = json.loads((run / ("power.json" if windows else "result.json")).read_text(encoding="utf-8-sig"))
    data = {"run": run.name, "guest": "Windows" if windows else "Linux",
            "passed": report["passed"], "sessions": []}
    if windows:
        data["guestResetEvents"] = sum(
            e["event"] == "RESET" and e["data"]["guest"] for e in report["resets"]
        )
        data["runtime"] = {Path(r["Path"]).name: r["Hash"] for r in report["runtime"]}
        if report["boots"] and (probe := report["boots"][0].get("httpsProbe")):
            data["initialHTTPS"] = {k: probe[k] for k in ("startedUtc", "elapsedMs", "exitCode")}
        procs = {}
        checkpoints = {}
        for index, b in enumerate(report["boots"]):
            # ConfirmValidation persists the network result before the PID
            # checks. A failed, partial boot is never a completed cycle.
            if not report["passed"] and not {"ticks", "pid"} <= b.keys():
                data["incompleteBoot"] = {"index": index, "sshSeconds": b.get("sshSeconds")}
                if index == 0 and (run / "boots.txt").is_file():
                    pids = [int(line.split()[0]) for line in lines(run / "boots.txt") if line.strip()]
                    if len(pids) == 1 and (run / f"meter-{pids[0]}.jsonl").is_file():
                        procs[None] = {"pid": pids[0], "boots": []}
                break
            rec = procs.setdefault(b["ticks"], {"pid": b["pid"], "boots": []})
            if rec["pid"] != b["pid"]:
                raise ValueError("Process identity changed")
            shell = "\n".join(b.get("shell", []))
            first = re.search(r"first_present_us=(\d+)", shell)
            rec["boots"].append({
                "sshSeconds": round(b["sshSeconds"], 3),
                "shellPresentUs": int(first[1]) if first else None,
                "restricted": "admin_effective=0 integrity=8192" in shell,
                "readbacks": [v for v in ("NVIDIA", "Intel") if "VENUS-DRAW-PASS" in b.get(v, [])],
                "handles": b.get("handles"), "privateBytes": b.get("privateBytes"),
                "usernet": b.get("usernet"),
                "committedBytes": {
                    a["vendor"]: [a["local"]["committedBytes"], a["nonlocal"]["committedBytes"]]
                    for a in (b.get("kmt") or {}).get("adapters", [])
                },
            })
            if b.get("gpu") and b.get("usernet"):
                # PowerShell records process start as local DateTime ticks.
                if b["pid"] not in checkpoints:
                    path = run / f"meter-{b['pid']}.jsonl"
                    checkpoints[b["pid"]] = checkpoint_rows(path) if path.is_file() else []
                local = datetime.fromisoformat(b["gpu"][0]["Timestamp"]).replace(tzinfo=None)
                delta = local - datetime.min
                age = ((delta.days * 86400 + delta.seconds) * 10**7
                       + delta.microseconds * 10 - b["ticks"]) / 10000
                rec["boots"][-1]["host"] = match_sample(checkpoints[b["pid"]], age)
            rec["poweroff"] = b.get("shutdown", False)
        sessions = list(procs.values())
    else:
        data.update({k: report.get(k) for k in ("images", "runtime", "timer", "kernel_timer", "accel")})
        sessions = report["sessions"]
    for i, session in enumerate(sessions):
        pid = session.get("pid")
        path = run / f"meter-{pid if windows else i}.jsonl"
        if path.is_file() and path.stat().st_size:
            session["meter"] = meter(path, pid)
        trace = run / f"power-{i}.trace"
        if trace.is_file():
            session["trace"] = host(trace)
        data["sessions"].append(session)
    return data


if len(sys.argv) == 3 and sys.argv[1] == "--soak":
    print(json.dumps(soak(Path(sys.argv[2])), separators=(",", ":")))
    sys.exit(0)
if len(sys.argv) == 3 and sys.argv[1] == "--power":
    print(json.dumps(lifecycle(Path(sys.argv[2])), separators=(",", ":")))
    sys.exit(0)
if len(sys.argv) == 3 and sys.argv[1] in ("--trace", "--meter"):
    path = Path(sys.argv[2])
    if sys.argv[1] == "--trace":
        data = host(path)
    else:
        data = meter(path, int(path.stem.split("-")[-1]))
    print(json.dumps(data, separators=(",", ":")))
    sys.exit(0)
if len(sys.argv) not in (2, 3):
    sys.exit("Usage: v27-summary.py RUN_DIR [METER.jsonl]")
run = Path(sys.argv[1])
report = json.loads((run / "presentation.json").read_text(encoding="utf-8-sig"))
phases = report["phases"]
result = {
    **{
        key: report.get(key)
        for key in ("build", "clone", "backend", "passed", "failure")
    },
    "runtime": {Path(r["Path"]).name: r["Hash"] for r in report["runtime"]},
    "enginePeaks": report.get("enginePeaks"),
    "guestSubmissions": {
        phase: guest(run / (phase + ".log")) for phase in sorted(phases)
    },
    "hostPixels": {
        phase: {k: p[k] for k in ("samples", "dynamic", "input", "closed", "resized", "readback") if k in p}
        for phase, p in phases.items()
    },
    "hostTrace": host(run / "scanout.trace"),
    "meter": None,
}
if len(sys.argv) == 3:
    pid = int(list(lines(run / "boots.txt"))[-1].split()[0])
    result["meter"] = meter(Path(sys.argv[2]), pid)
print(json.dumps(result, separators=(",", ":")))

"""uv run --no-project python tests/v27-linux-summary.py dist/m20/linux-... [...]

One entry per invocation of tests/linux.py, including failed or partial matrices.
Optional --stderr FILE can be repeated for additional traceback logs. GPU checks
are independent of subsequent restart/shutdown. Meter ranges are [min,max],
CPU percent uses one logical processor as 100, and GPU peaks are per segment.
"""

import argparse
import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path

STAGES = ("m0", "m1", "m2", "m22", "m3", "m4")
MARKERS = (
    "M1-PASS",
    "VENUS-DRAW-PASS",
    "REOPEN-READY",
    "DESKTOP-END",
    "EDIT-SAVED",
    "READ-SAVED",
    "ZED-PASS",
    "TERMINAL-READY",
    "TLS-PASS",
    "GIT-COMMIT-PASS",
    "SANDBOX-PASS",
    "ACP-V1-AUTH-REQUIRED",
    "PERSISTENCE-PASS",
)


def read(path):
    return (
        path.read_text(encoding="utf-8-sig", errors="replace") if path.is_file() else ""
    )


def metadata(path):
    return json.loads(read(path)) if path.is_file() else {}


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def runtime(run, result):
    # Never assign a later release's source revisions to a previous experiment.
    backend = result["backend"]
    hashes = {
        "qemu-system-x86_64.exe": read(run / "qemu.sha256").strip().lower(),
        "libvirglrenderer-1.dll": result["renderer_sha256"].lower(),
    }
    if not all(re.fullmatch(r"[0-9a-f]{64}", v) for v in hashes.values()):
        raise ValueError("Missing runtime hashes")
    lock = {"sha256": hashes}
    release = run.parent.parent / "v27"
    for base in (run.parent, release, *sorted(release.glob("archive-*"))):
        path = base / backend / "runtime.json"
        build = metadata(path.with_name("build.json"))
        if not build or not path.is_file():
            continue
        files = {entry["name"]: entry["Hash"].lower() for entry in metadata(path)}
        if not hashes.items() <= files.items():
            continue
        if digest(path) != build["runtimeSHA256"].lower():
            raise ValueError("Runtime manifest hash mismatch")
        for key in (
            "qemuCommit",
            "rendererCommit",
            "runtimeSHA256",
            "toolchainSHA256",
            "keycodemapdb",
        ):
            if key in build:
                lock[key] = build[key].lower()
        break
    return lock


def image(stage, images):
    audit = metadata(stage / "audit.json")
    if not audit:
        return None
    lock = {"bzImage": audit["kernel_sha256"], "rootfs.ext2": audit["sha256"]}
    if (stage / "tools.ext2").is_file():
        lock["tools.ext2"] = digest(stage / "tools.ext2")
    build = read(stage / "build.txt")
    packages = metadata(stage / "packages.json")
    versions = {
        name: packages[name]["version"]
        for name in ("linux", "systemd", "nu-min", "mesa3d", "git")
        if name in packages
    }
    for name, pattern in (
        ("buildroot", r"^Buildroot ([\d.]+)"),
        ("zedCommit", r"(?:dsoyet/zed|Zed) ([0-9a-f]{40})"),
        ("codex-acp", r"codex-acp ([\d.]+)"),
    ):
        if found := re.search(pattern, build):
            versions[name] = found[1]
    lock["versions"] = versions
    key = stage.name + "-" + lock["rootfs.ext2"][:12]
    if images.setdefault(key, lock) != lock:
        raise ValueError("Inconsistent image set for the same rootfs")
    return key


def summary(mode, path):
    tool = Path(__file__).with_name("v27-summary.py")
    return json.loads(subprocess.check_output([sys.executable, tool, mode, path]))


def meter(path):
    raw = summary("--meter", path)
    result = {
        key: raw[key]
        for key in (
            "pid",
            "samples",
            "exitCode",
            "ageMs",
            "workingSetBytes",
            "privateBytes",
            "cpuPercent",
            "modules",
            "moduleSamples",
            "sdlModules",
            "windowSamples",
            "visible",
            "hwnds",
            "handleSamples",
            "handles",
        )
    }
    result["gpuPeakBytes"] = {
        gpu: {
            segment: {
                key: stats[segment][key][-1] for key in ("committedBytes", "usageBytes")
            }
            for segment in ("local", "nonlocal")
        }
        for gpu, stats in raw["gpu"].items()
    }
    return result


def errors(run, extra):
    # A combined stderr may contain several stages, runs or machine-local paths.
    paths = [*extra, run.with_suffix(".err"), run / "stderr.log"]
    paths.extend(sorted((run.parent.parent / "v27").glob("*linux*.err")))
    paths.extend(sorted((run.parent.parent / "v27").glob("*m4-local*.err")))
    messages = {}
    for path in paths:
        for block in (
            read(path).replace("\\", "/").split("Traceback (most recent call last):")
        ):
            stage = re.search(rf"{re.escape(run.name)}/(m\d+)/\w+\.py", block)
            exc = re.search(r"^\w+Error: (.*)", block, re.MULTILINE)
            if stage and exc:
                messages.setdefault(stage[1], exc[1])
    return messages


def watchdog_elapsed(stage, meters):
    # EOF alone does not prove a timeout. Compare the meter or frame timestamps
    # with the watchdog in the copied harness, allowing for the sampling period.
    timer = re.search(
        r"threading.Timer\((\d+) if editor else (\d+), vm.kill",
        read(stage / "test.py"),
    )
    if not timer:
        return False
    limit = int(timer[1 if stage.name in ("m3", "m4") else 2])
    if any(m.get("ageMs") and m["ageMs"][-1] >= (limit - 1) * 1000 for m in meters):
        return True
    stamps = re.findall(
        r"^win32_vk_frame \w+ end_us=(\d+)", read(stage / "gpu.trace"), re.MULTILINE
    )
    return bool(stamps) and int(stamps[-1]) - int(stamps[0]) >= (limit - 1) * 1_000_000


def failure(stage, message, boot, meters):
    # Emit a bounded category, never the command line, traceback or guest text.
    if "Missing unknown-CA alert" in message:
        return "missingTlsAlert"
    if "BAD-CERT-CURL-28" in boot and "TLS-PASS" not in boot:
        return "tlsControlTimeout"
    if "Obscured display" in message:
        return "obscuredDisplay"
    if "Kernel panic" in boot:
        return "kernelPanic"
    if (
        "failed to initialize venus renderer" in boot
        or "renderer initialization" in message
    ):
        return "venusInit"
    if "Unclean shutdown" in message:
        return "uncleanShutdown"
    timeout = watchdog_elapsed(stage, meters)
    if "Missing b'login: '" in message or (
        "Linux version " in boot
        and "login: " not in boot.rsplit("reboot: Restarting system", 1)[-1]
    ):
        phase = "reboot" if "reboot: Restarting system" in boot else "boot"
        return phase + ("LoginTimeout" if timeout else "LoginMissing")
    if timeout:
        return "stageTimeout"
    if "Missing b" in message:
        return "guestMarkerMissing"
    if "Meter" in message or "PID evidence" in message:
        return "meter"
    return "stageFailed"


def stage_result(stage, images, failed, message):
    boot = read(stage / "boot.log")
    resume = read(stage / "resume.log")
    first, reboot, second = boot.partition("reboot: Restarting system")
    times = metadata(stage / "login-seconds.json")
    result = {
        "image": image(stage, images),
        "passed": not failed,
        "kernelStarts": boot.count("Linux version "),
        "login": "login: " in first,
        "hello": "Hello, Buildroot!" in first,
        "reboot": bool(reboot),
        "rebootLogin": "login: " in second,
        "poweroff": "reboot: Power down" in boot,
        "loginSeconds": {
            k: round(v, 3)
            for k, v in times.items()
            if k in ("boot.log", "reboot", "resume.log")
        },
        "markers": [m for m in MARKERS if m in boot or m in resume],
    }
    if stage.name == "m1":
        result["serialUid1001"] = "Uid:\t1001\t1001\t1001\t1001" in boot
    gpu = metadata(stage / "gpu.json")
    if gpu:
        result["gpu"] = {k: gpu[k] for k in ("passed", "wsi", "checks") if k in gpu}
        result["venusDrawPasses"] = boot.count("VENUS-DRAW-PASS")
        result["venusAdapters"] = [
            v for v in ("NVIDIA", "Intel") if "GPU Virtio-GPU Venus (" + v in boot
        ]
    if stage.name == "m22":
        result["flips"] = gpu.get("flips")
        result["engines3dPercent"] = [
            round(e["CookedValue"], 3) for e in gpu.get("engines", [])
            if e["InstanceName"].lower().endswith("_engtype_3d")
        ]
        result["sync"] = metadata(stage / "sync.json") or None
        if (stage / "gpu.trace").is_file():
            trace = summary("--trace", stage / "gpu.trace")
            result["fences"] = trace["fences"]
            result["wgl"] = trace["wglEvents"]
            result["glFrames"] = (trace["successBySource"] or {}).get("gl")
    if stage.name == "m4":
        result["tlsNegative"] = {
            "endpoint": "local" if "https://10.0.2.2:" in read(stage / "project.nu") else "wrong.host.badssl.com",
            "curl": int(m[1]) if (m := re.search(r"BAD-CERT-CURL-(\d+)", boot)) else None,
            "verificationError": int(m[1]) if (m := re.search(r"BAD-CERT-VERIFY-(\d+)", boot)) else None,
            "serverObservation": read(stage / "local-tls.txt").strip() or None,
        }
        result["resumeLogin"] = "login: " in resume
        result["resumePoweroff"] = "reboot: Power down" in resume
        result["acpInitializeV1"] = (
            "ACP initialize protocolVersion=1 agent=codex-acp " in boot
        )
        if "auth_required_seconds" in gpu:
            result["authRequiredSeconds"] = round(gpu["auth_required_seconds"], 3)
        result["ppmSHA256"] = {
            path.name: digest(path)
            for path in sorted(stage.glob("*.ppm"))
            if path.stem
            in (
                "LEFT",
                "MOVE",
                "LAST",
                "EDIT",
                "READ",
                "terminal0",
                "terminal1",
                "git",
                "diff",
                "agent",
            )
        }
    meters = sorted(stage.glob("meter-*-*.jsonl"))
    if meters:
        result["meter"] = [
            {"session": path.name.split("-")[1], **meter(path)} for path in meters
        ]
    if failed:
        result["failure"] = failure(stage, message, boot, result.get("meter", []))
    return result


def summarize(run, images, extra):
    data = metadata(run / "result.json")
    if not data:
        raise ValueError("Missing result.json. Only completed runs can be summarized")
    failures = data["failures"]
    messages = errors(run, extra) if failures else {}
    stages = {
        key: stage_result(
            run / key, images, key in failures, messages.get(key, failures.get(key))
        )
        for key in STAGES
        if (run / key).is_dir() or key in failures
    }
    if not stages or set(failures) - stages.keys() or data["passed"] != (not failures):
        raise ValueError("Inconsistent Linux stage results")
    return {
        "run": run.name,
        **{
            k: data[k]
            for k in ("backend", "passed", "timer", "kernel_timer", "accel", "meter")
            if k in data
        },
        "runtime": runtime(run, data),
        "stages": stages,
    }


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("runs", type=Path, nargs="+")
parser.add_argument("--stderr", type=Path, action="append", default=[])
args = parser.parse_args()
images = {}
runs = [summarize(run, images, args.stderr) for run in args.runs]
print(
    json.dumps({"images": images, "runs": runs}, separators=(",", ":"), allow_nan=False)
)

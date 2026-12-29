from pathlib import Path
import json
import re
import hashlib
import os
import shutil
import subprocess
import sys
import tempfile

if sys.argv[1:] not in ([], ["winq"], ["display"]):
    sys.exit("Usage: python tests/linux.py [winq|display]")
backend = sys.argv[1] if len(sys.argv) > 1 else "winq"
root = Path.cwd()
work = root / "dist/m20"
exe = work / backend / "qemu-system-x86_64.exe"
renderer = exe.with_name("libvirglrenderer-1.dll")
run = Path(tempfile.mkdtemp(prefix=f"linux-{backend}-", dir=work))
print(run, flush=True)
(run / "qemu.sha256").write_text(hashlib.sha256(exe.read_bytes()).hexdigest())
renderer_hash = hashlib.sha256(renderer.read_bytes()).hexdigest()
os.environ["M22_NATIVE_WSI"] = "1"
for override in ("M2_GL_ONLY", "WINQ_BLOB_GL", "WINQ_BLOB_VK", "WINQ_SAMPLE"):
    os.environ.pop(override, None)


def regress(stage, folder):
    src = root.parent / "buildroot/dist" / folder
    dst = run / stage
    dst.mkdir()
    files = ["bzImage", "rootfs.ext2", "tools.ext2", "audit.json", "build.txt",
             "packages.json", "test.py", "gpu.py", "gpu.nu", "check.nu"]
    if stage != "m2":
        files.extend(["desktop.py", "desktop.nu"])
    if stage == "m3":
        files.append("editor.nu")
    for name in files:
        shutil.copyfile(src / name, dst / name)
    harness = dst / "test.py"
    code = harness.read_text()
    launch = 'cmd = [\n    qemu, "-accel", "whpx",'
    if code.count(launch) != 1 or '"-snapshot"' not in code:
        raise RuntimeError("Unknown launch contract")
    # Older exports relied on the caller to select the host CPU.
    if '"-cpu"' not in code:
        code = code.replace(launch, launch + ' "-cpu", "host",')
    if code.count('"-cpu", "host"') != 1:
        raise RuntimeError("Unexpected WHPX CPU")
    code = code.replace(launch, launch.replace("qemu,", f"{str(exe)!r},"))
    if stage == "m22":
        gpu_path = dst / "gpu.py"
        gpu_path.write_text(gpu_path.read_text().replace("venus=on", "venus=on,stats=on"))
        events = ["cmd_res_unref", "cmd_ctx_destroy", "cmd_res_unmap_blob",
                  "fence_ctrl", "fence_resp", "inc_inflight_fences", "dec_inflight_fences"]
        (dst / "events").write_text("".join(f"virtio_gpu_{e}\n" for e in events))
        code = code.replace('"-accel", "whpx"', '"-D", "gpu.trace", "-trace", "events=events", "-accel", "whpx"')
    harness.write_text(code)
    gpu = dst / "gpu.py"
    gpu.write_text(gpu.read_text().replace("version 11.0.0", "version 11.2.0"))
    subprocess.run([sys.executable, "test.py", stage], cwd=dst, check=True)
    result = json.loads((dst / "gpu.json").read_text())
    if Path(result["dll"]) != renderer or result["sha256"] != renderer_hash:
        raise RuntimeError("Unexpected renderer")
    boot = (dst / "boot.log").read_text(errors="replace")
    if not result["passed"] or (stage != "m2" and result["wsi"] != "default"):
        raise RuntimeError(stage)
    if stage == "m2" and backend == "display" and not result["checks"].get("intel_hardware"):
        raise RuntimeError("Missing Intel readback and engine evidence")
    if stage == "m22":
        for value in ("GPU Virtio-GPU Venus (NVIDIA GeForce RTX 4080 Laptop GPU)",
                      "GPU Virtio-GPU Venus (Intel", "REOPEN-READY"):
            if value not in boot:
                raise RuntimeError(value)
        if boot.count("VENUS-DRAW-PASS") < 2 or not result["checks"]["animated"]:
            raise RuntimeError("Missing dual GPU or animation evidence")
        trace = (dst / "gpu.trace").read_text()
        sent = re.findall(r"fence_ctrl fence (0x\w+)", trace)
        done = re.findall(r"fence_resp fence (0x\w+)", trace)
        pending = re.findall(r"in-flight[+-] (\d+)", trace)
        counts = {key: trace.count("virtio_gpu_" + key) for key in events}
        counts["drained"] = bool(sent and sorted(sent) == sorted(done) and pending and pending[-1] == "0"
                                 and counts["inc_inflight_fences"] == counts["dec_inflight_fences"] == len(sent))
        (dst / "sync.json").write_text(json.dumps(counts, indent=2))
        if not all(counts.values()):
            raise RuntimeError(counts)
    if stage == "m3" and "ZED-PASS" not in boot:
        raise RuntimeError("Missing Wayland/Vulkan editor result")
    print(stage, result["checks"], flush=True)


# Keep evidence from all independent images, including the first failure.
failures = {}
for stage, folder in [("m2", "m23/m2"), ("m22", "m23/native"), ("m3", "m3")]:
    try:
        regress(stage, folder)
    except (OSError, RuntimeError, ValueError, KeyError, subprocess.CalledProcessError) as exc:
        failures[stage] = str(exc)
        print(stage, exc, file=sys.stderr, flush=True)
(run / "result.json").write_text(json.dumps({
    "backend": backend, "renderer_sha256": renderer_hash, "failures": failures, "passed": not failures
}, indent=2))
if failures:
    sys.exit("Failed Buildroot stages: " + ", ".join(failures))

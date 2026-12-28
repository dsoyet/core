from pathlib import Path
import json
import re
import hashlib
import os
import shutil
import subprocess
import sys
import tempfile

root = Path.cwd()
work = root / "dist/m20"
exe = work / "winq/qemu-system-x86_64.exe"
run = Path(tempfile.mkdtemp(prefix="linux-", dir=work))
print(run, flush=True)
(run / "qemu.sha256").write_text(hashlib.sha256(exe.read_bytes()).hexdigest())
os.environ["M22_NATIVE_WSI"] = "1"
os.environ.pop("M2_GL_ONLY", None)
for stage, folder in [("m2", "m23/m2"), ("m22", "m23/native"), ("m3", "m3")]:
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
    code = harness.read_text().replace("cmd = [\n    qemu,", f"cmd = [\n    {str(exe)!r}, '-cpu', 'host',")
    if repr(str(exe)) not in code:
        raise RuntimeError("Unknown launch contract")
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
    boot = (dst / "boot.log").read_text(errors="replace")
    if not result["passed"] or (stage != "m2" and result["wsi"] != "default"):
        raise RuntimeError(stage)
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
        counts["drained"] = bool(sent and sorted(sent) == sorted(done) and pending and pending[-1] == "0")
        (dst / "sync.json").write_text(json.dumps(counts, indent=2))
        if not all(counts.values()):
            raise RuntimeError(counts)
    if stage == "m3" and "ZED-PASS" not in boot:
        raise RuntimeError("Missing Wayland/Vulkan editor result")
    print(stage, result["checks"], flush=True)

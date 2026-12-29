"""Run from the core root on an exclusive, visible Windows desktop.

uv run --no-project python tests/v27-linux-power.py
Exercises console boot and power transitions. No guest desktop or 3D workload.
"""

import ctypes
import hashlib
import json
import os
import shutil
import subprocess
import tempfile
import threading
import time
import uuid
from pathlib import Path

from qemu_session import require_exclusive

root = Path.cwd()
release = root / "dist/v27"
source = root.parent / "buildroot/dist/m23/native"
exe = release / "native-min/qemu-system-x86_64.exe"
meter = release / "meter.exe"
timer = os.environ.get("CORE_LINUX_TIMER") or "default"
if timer not in ("default", "lapic", "userspace"):
    raise SystemExit("CORE_LINUX_TIMER must be default, lapic or userspace")
kernel_timer = "lapic=notscdeadline" if timer == "lapic" else ""
accel = "whpx,kernel-irqchip=off" if timer == "userspace" else "whpx"
run = Path(tempfile.mkdtemp(prefix="linux-power-", dir=release))
print(run, flush=True)
report = {
    "passed": False,
    "timer": timer,
    "kernel_timer": kernel_timer or "default",
    "accel": accel,
    "sessions": [],
}
seen = set()


def save():
    (run / "result.json").write_text(json.dumps(report, indent=2))


def verify(path, expected):
    with path.open("rb") as f:
        if hashlib.file_digest(f, "sha256").hexdigest() != expected.lower():
            raise RuntimeError(f"SHA-256 mismatch: {path}")


def prepare():
    pins = json.loads((root / "config/v27.json").read_text())
    meta = json.loads(exe.with_name("build.json").read_text())
    if (
        meta["variant"] != "native-min"
        or meta["qemuCommit"] != pins["qemu"]
        or meta["rendererCommit"] != pins["renderer"]
        or "SDL" not in meta["configuration"]["disabled"]
    ):
        raise RuntimeError("Unexpected runtime")
    manifest = exe.with_name("runtime.json")
    verify(manifest, meta["runtimeSHA256"])
    for entry in json.loads(manifest.read_text()):
        verify(exe.with_name(entry["name"]), entry["Hash"])
    if not meter.is_file():
        raise FileNotFoundError(meter)
    audit = json.loads((source / "audit.json").read_text())
    if not audit["audited_files"] or audit["errors"]:
        raise RuntimeError("Buildroot audit failed")
    images = {
        "bzImage": "121e399717263344a06018e4560e01f2021864bde59ef63189f2781813004c7f",
        "rootfs.ext2": "78804a2017afe38b94af9ae326f0960cd75ec4f6ce0e13c4c60e8ff6e070587e",
    }
    if (
        audit["kernel_sha256"] != images["bzImage"]
        or audit["sha256"] != images["rootfs.ext2"]
    ):
        raise RuntimeError("Expected accepted M2.3 native images")
    for name, digest in images.items():
        shutil.copyfile(source / name, run / name)
        verify(run / name, digest)
    report.update(images=images, runtime=meta["runtimeSHA256"])
    # Keep the accepted Buildroot serial login and read-only Nu script disk contract.
    script = b"""$env.SYSTEMD_COLORS = '0'
if not ($nu.is-interactive and $nu.is-login) { error make {msg: 'login'} }
if ((^systemctl is-system-running --wait) != 'running') { error make {msg: 'systemd'} }
^hello
let boot = (open --raw /proc/sys/kernel/random/boot_id | str trim)
print $'CORE-BOOT-($boot)'
"""
    (run / "probe.raw").write_bytes(script + b" " * (-len(script) % 512))
    for key in ("WINQ_BLOB_VK", "WINQ_BLOB_GL", "WINQ_SAMPLE", "M2_GL_ONLY"):
        os.environ.pop(key, None)
    return [
        str(exe),
        "-accel",
        accel,
        "-cpu",
        "host",
        "-m",
        "1024M",
        "-machine",
        "q35",
        "-monitor",
        "none",
        "-nic",
        "user,model=virtio-net-pci,ipv6=off",
        "-snapshot",
        "-kernel",
        "bzImage",
        "-drive",
        "file=rootfs.ext2,format=raw,if=virtio",
        "-drive",
        "file=probe.raw,format=raw,if=virtio,readonly=on",
        "-append",
        "rootwait root=/dev/vda console=ttyS0 net.ifnames=0 systemd.show_status=false"
        + (f" {kernel_timer}" if kernel_timer else ""),
        "-serial",
        "stdio",
        "-vga",
        "none",
        "-device",
        "virtio-vga-gl,blob=on,hostmem=1G,venus=on,xres=640,yres=480",
        "-display",
        "win32-vulkan",
        "-d",
        "guest_errors",
    ]


def visible(pid):
    user = ctypes.windll.user32
    user.GetWindow.restype = ctypes.c_void_p
    windows = []

    @ctypes.WINFUNCTYPE(ctypes.c_int, ctypes.c_void_p, ctypes.c_ssize_t)
    def inspect(hwnd, _):
        owner = ctypes.c_ulong()
        h = ctypes.c_void_p(hwnd)
        user.GetWindowThreadProcessId(h, ctypes.byref(owner))
        if owner.value == pid and user.IsWindowVisible(h) and not user.GetWindow(h, 4):
            name = ctypes.create_unicode_buffer(256)
            user.GetClassNameW(h, name, 256)
            windows.append((hwnd, name.value))
        return 1

    if (
        not user.EnumWindows(inspect, 0)
        or len(windows) != 1
        or windows[0][1] != "WINQ-Vulkan"
    ):
        raise RuntimeError(f"Expected one visible native display: {windows}")
    return windows[0][0]


def serial(vm, log, session, reboots, start):
    cursor = b"\x1b[6n"

    def expect(marker):
        data = bytearray()
        while not data.endswith(marker):
            byte = vm.stdout.read(1)
            if not byte:
                raise RuntimeError(f"Missing {marker!r}, see serial log")
            log.write(byte)
            data.extend(byte)
            if byte == b"\n":
                log.flush()
            if data.endswith(cursor):
                vm.stdin.write(b"\x1b[1;1R")
                vm.stdin.flush()
            if data.endswith(
                (
                    b"Error: nu::",
                    b"failed to initialize venus renderer",
                    b"Kernel panic",
                )
            ):
                raise RuntimeError("Guest or renderer failure")
        return data

    def poweroff():
        send(b"systemctl poweroff")
        tail = vm.stdout.read()
        log.write(tail)
        if vm.wait(timeout=10) or b"reboot: Power down" not in tail:
            raise RuntimeError("Unclean shutdown")
        session["poweroff"] = True

    def send(line):
        for byte in line + b"\n":
            vm.stdin.write(bytes([byte]))
            vm.stdin.flush()
            time.sleep(0.04)

    for i in range(reboots + 1):
        timer = threading.Timer(90, vm.kill)
        timer.start()
        try:
            expect(b"login: ")
            seconds = round(time.monotonic() - start, 3)
            send(b"root")
            expect(cursor)
            time.sleep(0.3)
            send(b"source /dev/vdb")
            expect(b"Hello, Buildroot!\r\n")
            expect(b"CORE-BOOT-")
            boot = uuid.UUID(expect(b"\r\n").strip().decode("ascii"))
            if not boot.int or boot in seen:
                raise RuntimeError("Missing boot ID change")
            seen.add(boot)
            hwnd = visible(vm.pid)
            if session.setdefault("hwnd", hex(hwnd)) != hex(hwnd):
                raise RuntimeError("Display replaced across reboot")
            session["boots"].append({"id": str(boot), "loginSeconds": seconds})
            save()
            print(vm.pid, i, boot, seconds, flush=True)
            expect(cursor)
            time.sleep(0.3)
            start = time.monotonic()
            try:
                require_exclusive(vm.pid)
            except RuntimeError:
                poweroff()
                raise
            if i < reboots:
                send(b"systemctl reboot")
                expect(b"reboot: Restarting system")
            else:
                poweroff()
        finally:
            timer.cancel()


def exercise(index, reboots):
    require_exclusive()
    session = {"boots": [], "poweroff": False}
    report["sessions"].append(session)
    path = run / f"meter-{index}.jsonl"
    with (run / f"boot-{index}.log").open("wb") as log:
        start = time.monotonic()
        vm = subprocess.Popen(
            cmd,
            cwd=run,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        observer = None
        try:
            session["pid"] = vm.pid
            save()
            observer = subprocess.Popen(
                [meter, str(vm.pid), path, "500"], cwd=run, stderr=log
            )
            serial(vm, log, session, reboots, start)
        finally:
            if vm.poll() is None:
                vm.kill()
            vm.wait(timeout=10)
            if observer:
                try:
                    observer.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    observer.kill()
                    observer.wait(timeout=5)
                    raise
        if observer.returncode:
            raise RuntimeError("Meter failed")
    rows = [json.loads(s) for s in path.read_text().splitlines()]
    if (
        not rows
        or rows[-1].get("exitCode") != 0
        or any(r["pid"] != vm.pid for r in rows)
    ):
        raise RuntimeError("Incomplete process observation")
    samples = rows[:-1]
    if not any(r["windows"] for r in samples) or not any(
        r["sdlModules"] == [] for r in samples
    ):
        raise RuntimeError("Missing window or module evidence")
    for r in samples:
        windows = r["windows"] or []
        if (
            r["sdlModules"]
            or len(windows) > 1
            or any(hex(int(w["hwnd"], 16)) != session["hwnd"] for w in windows)
        ):
            raise RuntimeError("Unexpected SDL module or visible window")
    session["samples"] = len(samples)
    save()


try:
    cmd = prepare()
    exercise(0, 20)
    for cold in range(1, 6):
        exercise(cold, 0)
    report["passed"] = True
except BaseException as exc:
    report["failure"] = repr(exc)
    raise
finally:
    save()

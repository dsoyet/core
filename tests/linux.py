from pathlib import Path
from contextlib import contextmanager, nullcontext
import inspect
import json
import re
import hashlib
import os
import shutil
import subprocess
import sys
import tempfile

if len(sys.argv) > 1 and sys.argv[1] not in ("winq", "display", "native-min", "native-compat"):
    sys.exit("Usage: python tests/linux.py [winq|display|native-min|native-compat] [stages...]")
backend = sys.argv[1] if len(sys.argv) > 1 else "winq"
native = backend.startswith("native-")
console = sys.argv[1:] == ["native-min", "m0", "--console"]
if "--console" in sys.argv and not console:
    sys.exit("Console capture requires native-min m0 --console")
load = sys.argv[1:] == ["native-min", "m22", "--load"]
if "--load" in sys.argv and not load:
    sys.exit("Concurrent GPU load requires native-min m22 --load")
if load:
    import linux_load


def require_exclusive(pid=None):
    """Check other QEMU instances without spawning tasklist for each desktop frame."""
    import ctypes as c
    from ctypes import wintypes as w

    class Entry(c.Structure):
        _fields_ = [("size", w.DWORD), ("usage", w.DWORD), ("pid", w.DWORD),
                    ("heap", c.c_size_t), ("module", w.DWORD), ("threads", w.DWORD),
                    ("parent", w.DWORD), ("priority", w.LONG), ("flags", w.DWORD),
                    ("name", w.WCHAR * 260)]

    kernel = c.WinDLL("kernel32", use_last_error=True)
    kernel.CreateToolhelp32Snapshot.restype = w.HANDLE
    handle = w.HANDLE(kernel.CreateToolhelp32Snapshot(2, 0))  # TH32CS_SNAPPROCESS
    if handle.value == w.HANDLE(-1).value:
        raise c.WinError(c.get_last_error())
    try:
        entry = Entry(size=c.sizeof(Entry))
        found = []
        more = kernel.Process32FirstW(handle, c.byref(entry))
        while more:
            if entry.name.lower() == "qemu-system-x86_64.exe":
                found.append(entry.pid)
            more = kernel.Process32NextW(handle, c.byref(entry))
        if c.get_last_error() != 18:  # ERROR_NO_MORE_FILES
            raise c.WinError(c.get_last_error())
        if found != ([] if pid is None else [pid]):
            raise RuntimeError("Exclusive QEMU session required")
    finally:
        kernel.CloseHandle(handle)


require_exclusive()
exclusive_source = inspect.getsource(require_exclusive)
root = Path.cwd()
meter = root / "dist/v27/meter.exe"
sample = meter.is_file()
timer = os.environ.get("CORE_LINUX_TIMER") or "default"
if timer not in ("default", "lapic", "userspace"):
    sys.exit("CORE_LINUX_TIMER must be default, lapic or userspace")
kernel_timer = "lapic=notscdeadline" if timer == "lapic" else ""
accel = "whpx,kernel-irqchip=off" if timer == "userspace" else "whpx"
work = root / "dist/m20"
exe = (root / "dist/v27" if native else work) / backend / "qemu-system-x86_64.exe"
if native:
    pin = json.loads((root / "config/v27.json").read_text())
    build = json.loads(exe.with_name("build.json").read_text())
    if build["qemuCommit"] != pin["qemu"] or build["rendererCommit"] != pin["renderer"]:
        raise RuntimeError("Native release lock mismatch")
    manifest = exe.with_name("runtime.json").read_bytes()
    if hashlib.sha256(manifest).hexdigest().upper() != build["runtimeSHA256"]:
        raise RuntimeError("Runtime manifest mismatch")
    for entry in json.loads(manifest):
        path = exe.with_name(entry["name"])
        if hashlib.sha256(path.read_bytes()).hexdigest().upper() != entry["Hash"]:
            raise RuntimeError(f"Unexpected runtime file {path.name}")
renderer = exe.with_name("libvirglrenderer-1.dll")
run = Path(tempfile.mkdtemp(prefix=f"linux-{backend}-", dir=work))
print(run, flush=True)
(run / "qemu.sha256").write_text(hashlib.sha256(exe.read_bytes()).hexdigest())
renderer_hash = hashlib.sha256(renderer.read_bytes()).hexdigest()
os.environ["M22_NATIVE_WSI"] = "1"
for override in ("M2_GL_ONLY", "WINQ_BLOB_GL", "WINQ_BLOB_VK", "WINQ_SAMPLE"):
    os.environ.pop(override, None)


@contextmanager
def observe(vm, meter, images, logfile):
    """Runs inside the copied harness, once per QEMU process, including M4 resume."""
    path = images / f"meter-{Path(logfile).stem}-{vm.pid}.jsonl"
    observer = None
    try:
        with path.with_suffix(".log").open("xb") as errors:
            observer = subprocess.Popen(
                [meter, str(vm.pid), path, "500"], cwd=images,
                stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=errors,
                creationflags=subprocess.CREATE_NO_WINDOW,
            )
        yield
    finally:
        # A failed meter launch precedes the harness's own VM timeout and cleanup.
        if vm.poll() is None:
            vm.kill()
        if observer:
            try:
                observer.wait(timeout=10)
            except subprocess.TimeoutExpired:
                observer.kill()
                observer.wait(timeout=5)
                raise
    if observer.returncode:
        raise RuntimeError(f"Meter exited with {observer.returncode}, see {path.with_suffix('.log')}")
    rows = [json.loads(line) for line in path.read_text().splitlines()]
    if (len(rows) < 2 or rows[-1].get("exitCode") != vm.returncode
            or any(row.get("pid") != vm.pid for row in rows)):
        raise RuntimeError(f"Incomplete or mismatched PID evidence in {path}")


def capture_console(vm, images, cmd, send, expect, log, phase):
    """Run in the disposable M0 harness. The two desktop PNGs require visual review."""
    marker = "CORE-VGA-" + phase.upper()
    send(f"(echo {marker} && hello) >/dev/tty1; echo VGA-RC:$?".encode())
    expect(b"\nVGA-RC:")
    status = vm.stdout.readline()
    log.write(status)
    if status.strip() != b"0":
        raise RuntimeError(f"Writing {marker} to tty1 failed, see boot.log")
    path = images / "console.json"
    report = ({"pid": vm.pid, "hwnd": 0, "args": cmd, "host": [], "visualVerdict": "review-required"}
              if phase == "boot" else json.loads(path.read_text()))
    if vm.poll() is not None or vm.pid != report["pid"]:
        raise RuntimeError("M0 console process changed")
    png = images / f"{phase}.png"
    report["hwnd"] = int(subprocess.check_output(
        ["pwsh", "-NoProfile", "-File", images / "v27-screen.ps1", "-CapturePid", str(vm.pid),
         "-ExpectedHwnd", str(report["hwnd"]), "-PngFile", png],
        stdin=subprocess.DEVNULL, creationflags=subprocess.CREATE_NO_WINDOW, timeout=20,
    ))
    report["host"].append({"hwnd": report["hwnd"], "file": png.name, "marker": marker,
                           "sha256": hashlib.sha256(png.read_bytes()).hexdigest()})
    path.write_text(json.dumps(report, indent=2))
    if phase == "reboot" and report["host"][0]["sha256"] == report["host"][1]["sha256"]:
        raise RuntimeError("No visible console transition")


# One suite can span many minutes. Freeze helper sources at startup so a
# later worktree update cannot mix new source lines with old code objects.
observer_source = inspect.getsource(observe) if sample else ""
console_source = inspect.getsource(capture_console) if console else ""


def instrument(code):
    before_boot = "\ntimings = {}\n"
    vm_scope = "\n    ) as vm:\n"
    if code.count(before_boot) != 1 or code.count(vm_scope) != 1:
        raise RuntimeError("Unexpected Buildroot VM lifecycle")
    setup = ""
    if kernel_timer:
        setup += f'\ncmd[cmd.index("-append") + 1] += " {kernel_timer}"\n'
    if accel != "whpx":
        setup += f'\ncmd[cmd.index("-accel") + 1] = "{accel}"\n'
    if console:
        # Keep ttyS0 last for the original ash login. Affect only the copied harness.
        setup += """
idx = cmd.index("-append") + 1
args = [a for a in cmd[idx].split() if a != "nomodeset" and not a.startswith("console=")]
cmd[idx] = " ".join(args + ["nomodeset", "console=tty0", "console=ttyS0"])
cmd.extend(["-vga", "std"])
""" + console_source
        launch = "cmd, cwd=images, stdin=subprocess.PIPE"
        restart = '                start = time.monotonic()\n                send(b"reboot")'
        shutdown = '                send(b"poweroff")'
        if (any(code.count(s) != 1 for s in (launch, restart, shutdown, '"-serial", "stdio"', '"-append",'))
                or '"-vga"' in code):
            raise RuntimeError("Unexpected M0 console contract")
        code = code.replace(launch, launch + ", creationflags=subprocess.CREATE_NO_WINDOW")
        for site, phase in ((restart, "boot"), (shutdown, "reboot")):
            call = f'                capture_console(vm, images, cmd, send, expect, log, "{phase}")\n'
            code = code.replace(site, call + site)
    if sample:
        setup += "\nfrom contextlib import contextmanager\n\n" + observer_source
        code = code.replace(vm_scope, f"\n    ) as vm, observe(vm, {str(meter)!r}, images, logfile):\n")
    return code.replace(before_boot, setup + before_boot)


@contextmanager
def local_rejection(project):
    """Serve an untrusted, name-matching certificate to the copied M4 client."""
    import socket
    import ssl
    import threading

    ucrt = root / "dist/m20/ucrt64"
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    with tempfile.TemporaryDirectory(dir=run) as temp:
        cert, key = Path(temp) / "test.pem", Path(temp) / "test.key"
        subprocess.run([
            ucrt / "bin/openssl.exe", "req", "-config", ucrt / "etc/ssl/openssl.cnf",
            "-x509", "-newkey", "rsa:2048", "-noenc", "-days", "1",
            "-subj", "/CN=10.0.2.2", "-addext", "subjectAltName=IP:10.0.2.2",
            "-keyout", key, "-out", cert,
        ], check=True, capture_output=True)
        context.load_cert_chain(cert, key)

    with socket.create_server(("127.0.0.1", 0)) as server:
        port = server.getsockname()[1]
        source = project.read_text()
        target = "https://wrong.host.badssl.com/"
        if source.count(target) != 1:
            raise RuntimeError("Unexpected M4 TLS endpoint")
        source = source.replace(target, f"--write-out '%{{ssl_verify_result}}' https://10.0.2.2:{port}/")
        check = "check ($bad.exit_code == 60)"
        project.write_text(source.replace(check, """print $'BAD-CERT-VERIFY-($bad.stdout)'
check (($bad.stdout | str trim) == '18') 'expected self-signed leaf'
check ($bad.exit_code == 60)"""))

        def handshake():
            try:
                with server.accept()[0] as client:
                    client.settimeout(8)
                    # Some clients finish TLS before checking the peer. An
                    # HTTP request would demonstrate acceptance, a handshake alone cannot.
                    with context.wrap_socket(client, server_side=True) as tls:
                        outcome = "application-data" if tls.recv(1) else "closed-without-data"
            except ssl.SSLError as exc:
                outcome = exc.reason
            except OSError:
                return
            (project.parent / "local-tls.txt").write_text(outcome or "unknown")

        worker = threading.Thread(target=handshake, daemon=True)
        worker.start()
        yield
        worker.join(10)
        if (project.parent / "local-tls.txt").read_text() not in (
            "TLSV1_ALERT_UNKNOWN_CA", "closed-without-data"
        ):
            raise RuntimeError("Unverified guest rejection of the local test certificate")


def regress(stage, folder):
    src = root.parent / "buildroot/dist" / folder
    dst = run / stage
    dst.mkdir()
    files = ["bzImage", "rootfs.ext2", "tools.ext2", "audit.json", "build.txt",
             "packages.json", "test.py", "gpu.py", "gpu.nu", "check.nu"]
    if stage == "m0":
        files = ["bzImage", "rootfs.ext2", "audit.json", "test.py", "build.txt"]
    elif stage == "m1":
        files.remove("tools.ext2")
        files.remove("gpu.py")
        files.remove("gpu.nu")
    elif stage != "m2":
        files.extend(["desktop.py", "desktop.nu"])
    if stage == "m4":
        files.extend(["editor.nu", "setup.nu", "project.nu", "term.nu",
                      "interaction.nu", "resume.nu", "empty-home.ext4"])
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
        if load:
            events.append("cmd_ctx_create")
            code = linux_load.install(dst, code)
        traces = "".join(f"virtio_gpu_{e}\n" for e in events)
        (dst / "events").write_text(traces + ("win32_vk_*\n" if native else ""))
        code = code.replace('"-accel", "whpx"', '"-D", "gpu.trace", "-trace", "events=events", "-accel", "whpx"')
    if stage == "m4":
        project = dst / "project.nu"
        check = "check ($bad.exit_code == 60)"
        source = project.read_text()
        if source.count(check) != 1:
            raise RuntimeError("Unexpected TLS rejection contract")
        project.write_text(source.replace(check, "print $'BAD-CERT-CURL-($bad.exit_code)'\n" + check))
        # No requests to the active Buildroot SDK VM. Keep the real terminal,
        # network, Git, ACP, reboot and persistent-home assertions.
        code = code.replace("                import bridge\n", "")
        code = code.replace("                server = bridge.start()\n", "")
        code = code.replace(', "remote.nu"', "").replace('.replace("BUILD_PORT", str(server.server_port))', "")
        code = code.replace("desktop-run 'nu -n /tmp/remote.nu'\\n", "")
        code = code.replace('            if m4 and logfile == "boot.log":\n                server.shutdown()\n                server.server_close()\n', "")
        code = code.replace("remote SDK and reboot passed.", "and reboot passed. Remote SDK excluded.")
        if "server." in code or "remote.nu" in code or "bridge" in code:
            raise RuntimeError("Unexpected SDK bridge contract")
    if stage in ("m0", "m1"):
        display = "win32-vulkan" if native else "sdl"
        code = code.replace('"-nographic"', f'"-serial", "stdio", "-display", "{display}"')
    if console:
        shutil.copyfile(root / "tests/v27-screen.ps1", dst / "v27-screen.ps1")
    code = instrument(code)
    compile(code, str(harness), "exec")
    harness.write_text(code)
    if stage in ("m0", "m1"):
        subprocess.run([sys.executable, "test.py", stage], cwd=dst, check=True)
        print(stage, "serial passed, review boot.png and reboot.png" if console else "passed", flush=True)
        return
    gpu = dst / "gpu.py"
    gpu.write_text(gpu.read_text().replace("version 11.0.0", "version 11.2.0"))
    if native:
        source = gpu.read_text()
        if source.count('"sdl,gl=on"') != 1:
            raise RuntimeError("Unexpected GL launch contract")
        # A WGL window DC may refer to its unused default GL framebuffer.
        # Read the visible desktop rectangle and reject obscured samples.
        if 'dc = user.GetDC(hwnd)' not in source:
            raise RuntimeError("Unknown window capture contract")
        source = source.replace("user.SetThreadDpiAwarenessContext(-4)",
                                "user.SetThreadDpiAwarenessContext(c.c_void_p(-4))")
        source = source.replace("    dc = user.GetDC(hwnd)", """
    if len([a for a, *_ in handles if a >= 40000]) != 1:
        raise RuntimeError("Expected one visible display")
    left = max(0, (user.GetSystemMetrics(0) - width) // 2)
    top = max(0, (user.GetSystemMetrics(1) - height) // 2 - 48)
    require_exclusive(pid)
    # Raise the test client within ordinary windows. Never set HWND_TOPMOST.
    if not user.SetWindowPos(w.HWND(hwnd), None, left, top, 0, 0, 0x11):
        raise c.WinError()
    if c.windll.dwmapi.DwmFlush() != 0:
        raise RuntimeError("Desktop composition unavailable")
    origin = w.POINT()
    if not user.ClientToScreen(hwnd, c.byref(origin)):
        raise RuntimeError("Missing display origin")
    for x in (0, width // 2, width - 1):
        for y in (0, height // 2, height - 1):
            point = w.POINT(origin.x + x, origin.y + y)
            hit = user.WindowFromPoint(point)
            if hit != hwnd:
                raise RuntimeError(f"Obscured display at {point.x},{point.y}: {hit:#x} != {hwnd:#x}")
    dc = user.GetDC(0)""")
        source = source.replace("height, dc, 0, 0, 0x00CC0020",
                                "height, dc, origin.x, origin.y, 0x00CC0020")
        source = source.replace("user.ReleaseDC(hwnd, dc)", "user.ReleaseDC(0, dc)")
        source = source.replace('capture_window(vm.pid, images / "cube.ppm")',
                                'capture_window(vm.pid, images / "cube.ppm", live=True)')
        source = source.replace('"sdl,gl=on"', '"win32-vulkan", "-d", "guest_errors"')
        source += "\n\n" + exclusive_source
        compile(source, str(gpu), "exec")
        gpu.write_text(source)
    with local_rejection(dst / "project.nu") if local_tls else nullcontext():
        subprocess.run([sys.executable, "test.py", stage], cwd=dst, check=True)
    result = json.loads((dst / "gpu.json").read_text())
    if Path(result["dll"]) != renderer or result["sha256"] != renderer_hash:
        raise RuntimeError("Unexpected renderer")
    boot = (dst / "boot.log").read_text(errors="replace")
    if not result["passed"] or (stage != "m2" and result["wsi"] != "default"):
        raise RuntimeError(stage)
    if stage == "m2" and backend != "winq" and not result["checks"].get("intel_hardware"):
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
        if load:
            linux_load.finish(dst, trace, counts)
        if not all(counts.values()):
            raise RuntimeError(counts)
    if stage == "m3" and "ZED-PASS" not in boot:
        raise RuntimeError("Missing Wayland/Vulkan editor result")
    if stage == "m4" and ("ACP-V1-AUTH-REQUIRED" not in boot or not (dst / "agent.ppm").is_file()):
        raise RuntimeError("Missing real ACP authentication prompt")
    print(stage, result["checks"], flush=True)


# Keep evidence from all independent images, including the first failure.
failures = {}
folders = {"m0": "m23/m0", "m1": ".", "m2": "m23/m2",
           "m22": "m23/native", "m3": "m3", "m4": "m4"}
local_tls = sys.argv[2:] == ["m4", "--local-cert"]
stages = ["m22"] if load else ["m0"] if console else ["m4"] if local_tls else sys.argv[2:] or ("m2", "m22", "m3")
for stage in stages:
    folder = folders[stage]
    try:
        regress(stage, folder)
    except (OSError, RuntimeError, ValueError, KeyError, subprocess.CalledProcessError) as exc:
        failures[stage] = str(exc)
        print(stage, exc, file=sys.stderr, flush=True)
(run / "result.json").write_text(json.dumps({
    "backend": backend, "renderer_sha256": renderer_hash,
    **({"load_rounds": linux_load.ROUNDS} if load else {}),
    "timer": timer, "kernel_timer": kernel_timer or "default", "accel": accel, "meter": sample,
    "m4_local_cert": local_tls, "failures": failures, "passed": not failures
}, indent=2))
if failures:
    sys.exit("Failed Buildroot stages: " + ", ".join(failures))

"""Exercise a paused, diskless VGA device and the real Win32 backend on CS64."""

import ctypes as ct
from ctypes import wintypes as wt
import json
from pathlib import Path
import re
import socket
import subprocess
import sys
import tempfile
import time


user = ct.windll.user32
user.SetThreadDpiAwarenessContext(ct.c_void_p(-4))


def rect(hwnd, get):
    r = wt.RECT()
    assert get(hwnd, ct.byref(r))
    return r.right - r.left, r.bottom - r.top


def check(exe, mode):
    with socket.socket() as server, tempfile.TemporaryFile() as log:
        server.bind(("127.0.0.1", 0))
        server.listen()
        server.settimeout(10)
        display = f"win32-vulkan,resize={mode},seamless=on,auto-recapture=off"
        vm = subprocess.Popen([
            exe, "-S", "-nodefaults", "-machine", "q35", "-accel", "whpx",
            "-cpu", "host", "-device", "virtio-vga", "-display", display,
            "-d", "guest_errors", "-qmp", f"tcp:127.0.0.1:{server.getsockname()[1]}",
        ], stderr=log)
        try:
            conn, _ = server.accept()
            with conn, conn.makefile("rb") as stream:
                conn.settimeout(5)
                assert "QMP" in json.loads(stream.readline())

                def qmp(cmd, **args):
                    msg = json.dumps({"execute": cmd, "arguments": args})
                    conn.sendall(msg.encode() + b"\r\n")
                    while True:
                        reply = json.loads(stream.readline())
                        if "event" not in reply:
                            assert "return" in reply, reply
                            return reply["return"]

                def out(fmt, port, value):
                    line = f"o /{fmt} {port} {value}"
                    result = qmp("human-monitor-command", **{"command-line": line})
                    assert not result, (line, result)

                def vbe(width, height):
                    # Select a visible mode via the emulated Bochs VBE registers.
                    for index, value in [(4, 0), (1, width), (2, height), (3, 16), (4, 1)]:
                        out("h", 0x1CE, index)
                        out("h", 0x1CF, value)
                    time.sleep(0.5)
                    return rect(hwnd, user.GetClientRect)

                qmp("qmp_capabilities")
                assert qmp("query-status")["status"] == "prelaunch"
                hwnd = user.FindWindowW("WINQ-Vulkan", None)
                pid = wt.DWORD()
                user.GetWindowThreadProcessId(hwnd, ct.byref(pid))
                assert hwnd and pid.value == vm.pid
                initial = rect(hwnd, user.GetClientRect)
                outer = rect(hwnd, user.GetWindowRect)
                dx, dy = (a - b for a, b in zip(outer, initial))
                out("b", 0x3C0, 0x20)
                first = vbe(800, 600)
                assert user.SetWindowPos(hwnd, 0, 40, 60, 960 + dx, 700 + dy, 0x14)
                manual = vbe(800, 600)
                last = vbe(2560, 1600)
                qmp("quit")
                assert vm.wait(timeout=10) == 0
        finally:
            if vm.poll() is None:
                vm.kill()
                vm.wait()
            log.seek(0)
            text = log.read().decode(errors="replace")
            print(mode, text, flush=True)

    assert "surface scanout=800x600" in text and "surface scanout=2560x1600" in text
    assert manual == (960, 700)
    if mode == "guest":
        work = wt.RECT()
        assert user.SystemParametersInfoW(48, 0, ct.byref(work), 0)
        scale = min(1, (work.right - work.left - dx) / 2560,
                    (work.bottom - work.top - dy) / 1600)
        assert first == (800, 600) and last == (round(2560 * scale), round(1600 * scale))
    else:
        assert first == initial and last == manual
    notices = re.findall(r"ui-info=(\d+x\d+)", text)
    expected = [f"{initial[0]}x{initial[1]}", "960x700"] if mode == "host" else []
    assert notices == expected, notices
    print(f"{mode} passed, clients {first} -> {manual} -> {last}, UI info {notices}")


if __name__ == "__main__":
    for policy in ("guest", "host", "fixed"):
        check(Path(sys.argv[1]).resolve(strict=True), policy)

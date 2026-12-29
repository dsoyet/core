"""Instrumentation for the optional native-min M2.2/M2.3 load run."""

import hashlib
import json
import re
import shutil
import time
from pathlib import Path

ROUNDS = 15


def replace_once(text, before, after):
    if text.count(before) != 1:
        raise RuntimeError(f"Unexpected load harness contract at {before!r}")
    return text.replace(before, after)


def install(dst, code):
    # Only the temporary harness copied into dist/m20 is changed.
    nu = dst / "desktop.nu"
    desktop = dst / "desktop.py"
    source = nu.read_text()
    if "PROBE_ANIMATE=1" not in source or "WAYLAND_DEBUG=client" not in source:
        raise RuntimeError("Missing animated DMA-BUF probe")
    # client() still prints startup protocol negotiation. Avoid replaying the
    # entire animated Wayland trace over ttyS0 on each later status() call.
    journal = "^journalctl -b --no-pager -o cat -u niri -u test-egl -u test-vk -u systemd-logind"
    source = replace_once(
        source,
        journal,
        "print (" + journal
        + r""" | lines | where {|s| $s !~ '^(\[|VULKAN-QUEUED|PRESENTED )' } | str join (char nl))""",
    )
    extra = Path(__file__).with_suffix(".nu").read_text()
    nu.write_text(
        replace_once(
            source, "layout initial\n", f"layout initial\n{extra}\nload-pair {ROUNDS}\n"
        )
    )
    hook = '        phases = [("LEFT",'
    source = replace_once(
        desktop.read_text(),
        hook,
        "        import linux_load\n"
        "        linux_load.observe(vm.pid, expect, images, capture_window)\n" + hook,
    )
    compile(source, str(desktop), "exec")
    desktop.write_text(source)
    shutil.copyfile(__file__, dst / "linux_load.py")
    # QEMU writes periodic stats to stderr, even in the middle of a UART
    # marker. Preserve those lines separately without altering the serial log.
    code = replace_once(
        code,
        "as log, subprocess.Popen(",
        'as log, (images / "qemu.log").open("wb") as diagnostics, subprocess.Popen(',
    )
    code = replace_once(code, "stderr=subprocess.STDOUT", "stderr=diagnostics")
    return replace_once(
        code, "360 if editor else 180, vm.kill", "360 if editor else 330, vm.kill"
    )


def measure(path):
    # The EGL client is solid green. The Vulkan client flips a red triangle
    # over blue, sometimes cropped horizontally by Niri. Track the vertical
    # imbalance of red pixels, which changes sign on a real flip.
    magic, size, depth, rgb = path.read_bytes().split(b"\n", 3)
    w, h = map(int, size.split())
    if magic != b"P6" or depth != b"255" or len(rgb) != w * h * 3:
        raise ValueError("Malformed load capture")
    pixels = list(zip(rgb[0::3], rgb[1::3], rgb[2::3]))
    red = (255, 0, 0)
    green = (0, 255, 0)
    blue = (0, 0, 255)
    r, g, b = (pixels.count(color) for color in (red, green, blue))
    upper = pixels[: (h // 2) * w].count(red)
    delta = upper - (r - upper)
    left = [pixels[i : i + w // 2] for i in range(0, w * h, w)]
    left_green = sum(row.count(green) for row in left)
    right_red = r - sum(row.count(red) for row in left)
    visible = (
        min(r, g, b) > 0.03 * w * h
        and abs(delta) > 0.015 * w * h
        and left_green > g / 2
        and right_red > r / 2
    )
    return {
        "red": r,
        "green": g,
        "blue": b,
        "topMinusBottomRed": delta,
        "greenLeft": left_green,
        "redRight": right_red,
        "visible": visible,
    }


def observe(pid, expect, images, capture):
    """Run inside the copied desktop.py while the original QMP connection stays open."""
    expect(b"LOAD-BEGIN\r\n")
    start = time.monotonic()
    path = images / "load.json"
    report = {"pid": pid, "passed": False, "rounds": []}
    path.write_text(json.dumps(report))
    for i in range(1, ROUNDS + 1):
        expect(f"LOAD-ROUND-{i}\r\n".encode())
        frames = []
        for j in range(3):
            if j:
                time.sleep(0.125)
            ppm = images / f"load-{i:02d}-{j}.ppm"
            capture(pid, ppm, live=True)
            frames.append(
                {
                    "seconds": round(time.monotonic() - start, 3),
                    "sha256": hashlib.sha256(ppm.read_bytes()).hexdigest(),
                    **measure(ppm),
                }
            )
        signs = {f["topMinusBottomRed"] > 0 for f in frames if f["visible"]}
        report["rounds"].append({"round": i, "frames": frames, "flip": len(signs) == 2})
        path.write_text(json.dumps(report))
    expect(b"LOAD-END\r\n")
    report["seconds"] = round(time.monotonic() - start, 3)
    path.write_text(json.dumps(report))


def finish(dst, trace, counts):
    # A draw process exits after readback. Validate guest context command
    # lifetimes across the whole run, including reuse of the same context IDs.
    path = dst / "load.json"
    report = json.loads(path.read_text())
    boot = (dst / "boot.log").read_text(errors="replace")
    load = boot.partition("LOAD-BEGIN\n")[2].partition("LOAD-END\n")[0]
    devices = re.findall(
        r"^GPU Virtio-GPU Venus \((Intel|NVIDIA).* driver venus ", load, re.MULTILINE
    )
    report["draws"] = {v: devices.count(v) for v in ("Intel", "NVIDIA")}
    report["readbacks"] = load.count("center=ff0000ff corner=ffff0000")
    active = set()
    invalid = 0
    for action, key in re.findall(
        r"^virtio_gpu_cmd_ctx_(create|destroy) ctx (0x\w+)", trace, re.MULTILINE
    ):
        if action == "create":
            invalid += key in active
            active.add(key)
        elif key in active:
            active.remove(key)
        else:
            invalid += 1

    rounds = report["rounds"]
    flips = sum(r["flip"] for r in rounds)
    report["roundsWithFlip"] = flips
    report["sync"] = counts
    report["checks"] = {
        "renderer": b"failed to initialize venus renderer"
        not in (dst / "qemu.log").read_bytes(),
        "completedPairs": len(rounds) == ROUNDS,
        "draws": devices == ["Intel", "NVIDIA"] * ROUNDS,
        "readbacks": report["readbacks"] == load.count("VENUS-DRAW-PASS") == ROUNDS * 2,
        "visible": all(f["visible"] for r in rounds for f in r["frames"]),
        "motion": flips * 2 >= ROUNDS,
        "contexts": not invalid
        and not active
        and counts["cmd_ctx_create"] >= 2 * ROUNDS,
        "sync": all(counts.values()),
    }
    report["passed"] = all(report["checks"].values())
    path.write_text(json.dumps(report, indent=2))
    if not report["passed"]:
        raise RuntimeError(report["checks"])

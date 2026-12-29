"""Test simulated display loss on a disposable native-min build after task v27:build.

Use --build-only without an exclusive desktop. No physical GPU reset is requested.
"""

import argparse
import asyncio
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

root = Path.cwd()
base = root / "dist/m20"
build = base / "native-min"
tools = base / "ucrt64/bin"
release = root / "dist/v27/native-min"
firmware = Path(r"C:\ProgramData\Scoop\global\apps\qemu\11.2.0\share\edk2-x86_64-code.fd")
firmware_hash = "3C50FF1F61152D1D859C091714B2EB491FCABA53AEFDB6449714DE12CC31DFAE"
test_exe = "qemu-simulated-loss.exe"
marker = "TEST simulated VK_ERROR_DEVICE_LOST after 3 successful presents"


def digest(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest().upper()


def verify(path, expected):
    if digest(path) != expected:
        raise RuntimeError(f"SHA-256 mismatch for {path}")


def isolated_ninja(run):
    # Keep implicit inputs and compiler/linker flags exactly as configured.
    # Only two edges exist in this graph. Even Ninja's logs live under run.
    original = (build / "build.ninja").read_text(encoding="utf-8")
    obj = "libsystem.a.p/ui_win32-vulkan.c.obj"
    source = "../native/ui/win32-vulkan.c"
    exe = "qemu-system-x86_64.exe"
    folder = Path(os.path.relpath(run, build)).as_posix()

    def block(prefix):
        matches = re.findall(r"^" + re.escape(prefix) + r".*(?:\n .*)*", original, re.M)
        if len(matches) != 1:
            raise RuntimeError(f"Unexpected Ninja block for {prefix}")
        return matches[0]

    compile_obj = block(f"build {obj}: c_COMPILER {source} ")
    link = block(f"build {exe}: c_LINKER_RSP ")
    if compile_obj.count(obj) != 3 or link.split(" | ")[0].split().count(obj) != 1:
        raise RuntimeError("Expected two depfile variables and direct UI object linkage")
    graph = "\n\n".join([
        f"builddir = {folder}",
        block("rule c_COMPILER\n"),
        block("rule c_LINKER_RSP\n"),
        compile_obj.replace(source, f"{folder}/win32-vulkan.c"),
        # Preserve the existing qemu-system-x86_64.exe.p/ object directory.
        link.replace(exe, f"{folder}/{test_exe}", 1),
    ]).replace(obj, f"{folder}/win32-vulkan.obj")
    path = run / "loss.ninja"
    path.write_text(graph + "\n", encoding="utf-8")
    return path


def prepare(run, report):
    pin = json.loads((root / "config/v27.json").read_text())
    meta = json.loads((release / "build.json").read_text())
    if (meta["variant"] != "native-min" or meta["qemuCommit"] != pin["qemu"]
            or meta["rendererCommit"] != pin["renderer"] or "SDL" not in meta["configuration"]["disabled"]):
        raise RuntimeError("Run task v27:build for the pinned native-min runtime")
    verify(base / "toolchain.ready", pin["toolchainSHA256"])
    manifest = release / "runtime.json"
    verify(manifest, meta["runtimeSHA256"])
    for entry in json.loads(manifest.read_text()):
        name = entry["name"]
        if name == "qemu-system-x86_64.exe":
            verify(build / name, entry["Hash"])
        elif re.fullmatch(r"[\w.-]+\.dll", name, re.I) and "sdl" not in name.lower():
            shutil.copyfile(release / name, run / name)
            verify(run / name, entry["Hash"])
        else:
            raise RuntimeError(f"Unexpected runtime entry {name}")

    # Read the pinned UI sources from Git. No patch is applied in either tree.
    for name in ("trace.h", "win32-vulkan.c"):
        data = subprocess.check_output(["git", "show", f"{pin['qemu']}:ui/{name}"], cwd=base / "native")
        (run / name).write_bytes(data)
    copy = run / "win32-vulkan.c"
    text = copy.read_text(encoding="utf-8")
    start = text.index("static bool wv_frame(")
    end = text.index("bool win_vk_present(", start)
    anchor = "        });\n    }\n    wait = g_get_monotonic_time();"
    frame = text[start:end]
    if frame.count("status = s->QueuePresentKHR(") != 1 or frame.count(anchor) != 1:
        raise RuntimeError("Unexpected wv_frame present contract")
    injection = f'''        }});
        static unsigned test_successful_presents;
        if (status == VK_SUCCESS && ++test_successful_presents == 3) {{
            error_report("{marker}");
            status = VK_ERROR_DEVICE_LOST;
        }}
    }}
    wait = g_get_monotonic_time();'''
    copy.write_text(text[:start] + frame.replace(anchor, injection) + text[end:], encoding="utf-8")
    ninja = isolated_ninja(run)
    report.update(qemuCommit=pin["qemu"], rendererCommit=pin["renderer"],
                  runtimeSHA256=meta["runtimeSHA256"], testSourceSHA256=digest(copy))
    env = dict(os.environ, PATH=str(tools) + os.pathsep + os.environ["PATH"], TEMP=str(run), TMP=str(run))
    with (run / "build.log").open("wb") as log:
        subprocess.run([tools / "ninja.exe", "-f", ninja, "-v"], cwd=build, env=env,
                       stdout=log, stderr=subprocess.STDOUT, check=True, timeout=180)
    report["testExeSHA256"] = digest(run / test_exe)


async def exercise(run, report):
    shutil.copyfile(firmware, run / "code.fd")
    verify(run / "code.fd", firmware_hash)
    args = [
        "-nodefaults", "-S", "-machine", "q35,usb=off", "-accel", "whpx", "-cpu", "host",
        "-smp", "2", "-m", "1G", "-vga", "std", "-display", "win32-vulkan",
        "-nic", "none", "-monitor", "none", "-serial", "none", "-qmp", "stdio",
        "-drive", "if=pflash,unit=0,format=raw,readonly=on,file=code.fd",
        "-L", str(release / "share"), "-trace", "enable=win32_vk_*,file=scanout.trace",
    ]
    report.update(firmwareSHA256=firmware_hash, args=args, status=[])
    env = {k: v for k, v in os.environ.items() if not k.startswith("WINQ_")}
    vm = await asyncio.create_subprocess_exec(
        run / test_exe, *args, cwd=run, env=env, creationflags=subprocess.CREATE_NO_WINDOW,
        stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
    )
    report["pid"] = vm.pid
    failed = asyncio.Event()

    async def log_errors():
        with (run / "qemu.err").open("wb") as log:
            async for line in vm.stderr:
                log.write(line)
                log.flush()
                if b"winq-vk: surface upload failed" in line:
                    failed.set()

    async def qmp(method=None):
        with (run / "qmp.jsonl").open("ab") as log:
            if method:
                data = json.dumps({"execute": method, "id": method}).encode() + b"\n"
                log.write(data)
                vm.stdin.write(data)
                await vm.stdin.drain()
            while True:
                line = await asyncio.wait_for(vm.stdout.readline(), 10)
                if not line:
                    raise RuntimeError("QMP disconnected")
                log.write(line)
                msg = json.loads(line)
                if "event" in msg:
                    continue
                if not method and "QMP" in msg:
                    return
                if msg.get("id") != method or "return" not in msg:
                    raise RuntimeError(f"Unexpected QMP reply {msg}")
                return msg["return"]

    errors = asyncio.create_task(log_errors())
    try:
        await qmp()
        await qmp("qmp_capabilities")
        await qmp("cont")
        await asyncio.wait_for(failed.wait(), 30)
        for delay in (0, 2):
            await asyncio.sleep(delay)
            state = await qmp("query-status")
            report["status"].append(state)
            if not state["running"] or state["status"] != "running":
                raise RuntimeError("Guest stopped after simulated display loss")
        await qmp("quit")
        if await asyncio.wait_for(vm.wait(), 10) != 0:
            raise RuntimeError("QEMU exited abnormally")
    finally:
        if vm.returncode is None:
            report["forcedStop"] = True
            vm.kill()
            await asyncio.wait_for(vm.wait(), 10)
        report["exitCode"] = vm.returncode
        await asyncio.wait_for(errors, 5)

    # The trace is flushed on quit. Every completed wv_frame submit is traced,
    # including the injected failure and any unwanted subsequent submissions.
    log = (run / "qemu.err").read_text(errors="replace")
    for expected in (marker, "winq-vk: status returned -4", "winq-vk: surface upload failed"):
        if log.count(expected) != 1:
            raise RuntimeError(f"Expected once in qemu.err: {expected}")
    trace = (run / "scanout.trace").read_text()
    frames = re.findall(r"win32_vk_frame (\w+) .*?status=(-?\d+)", trace)
    report["frames"] = frames
    if frames != [("surface", "0"), ("surface", "0"), ("surface", "-4")]:
        raise RuntimeError("Expected display submissions to stop after simulated device loss")
    report["passed"] = True


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-only", action="store_true")
    args = parser.parse_args()
    run = Path(tempfile.mkdtemp(prefix="loss-", dir=release.parent))
    print(run, flush=True)
    report = {"simulated": True, "hardwareFaultTested": False, "built": False,
              "buildOnly": args.build_only, "passed": None if args.build_only else False}
    try:
        prepare(run, report)
        report["built"] = True
        if not args.build_only:
            asyncio.run(exercise(run, report))
    except BaseException as error:
        report["failure"] = repr(error)
        raise
    finally:
        (run / "result.json").write_text(json.dumps(report, indent=2))


if __name__ == "__main__":
    main()

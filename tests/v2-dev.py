# /// script
# requires-python = ">=3.11"
# dependencies = ["asyncssh==2.25.0"]
# ///
"""Isolated CLI tests and module survey. Run against an SSH-ready V2 test VM."""
import argparse
import asyncio
import json
import os
from pathlib import Path
import subprocess
import tempfile
import uuid

import asyncssh

ROOT = Path(__file__).resolve().parents[1]
TOOLS = ROOT / "dist/m20/ucrt64/bin"
TARGET = "Administrator@127.0.0.1"


def compile_probe(directory):
    output = Path(directory) / "v2-modules.exe"
    subprocess.run(
        [TOOLS / "gcc.exe", "-Os", "-s", "-Wall", ROOT / "tests/v2-modules.c", "-o", output],
        cwd=directory, check=True, timeout=30, capture_output=True,
        env={**os.environ, "PATH": str(TOOLS) + os.pathsep + os.environ["PATH"]},
    )
    return output


def build_and_test():
    with tempfile.TemporaryDirectory() as work:
        binary = compile_probe(work)
        output = subprocess.check_output([binary, "--test"], timeout=5, cwd=work)
        if json.loads(output) != "test中.dll":
            raise ValueError("module name encoding failed")


async def build_server(client_key, server_key):
    # No host accounts, shell, SFTP, PTY or user-supplied source/arguments.
    class Server(asyncssh.SSHServer):
        def public_key_auth_supported(self):
            return True

        def validate_public_key(self, username, key):
            return username == "build" and key == client_key

    async def build(process):
        if process.command != "build-and-test" or build.used:
            process.exit(1)
            return
        build.used = True
        try:
            await asyncio.to_thread(build_and_test)
            process.stdout.write("build-ok\n")
            process.exit(0)
        except Exception:
            process.exit(1)

    build.used = False
    return await asyncssh.create_server(
        Server, "127.0.0.1", 0, server_host_keys=[server_key],
        process_factory=build, allow_pty=False, login_timeout=10,
    )


class Guest:
    def __init__(self, port, known_hosts):
        self.work = "C:/Core/probe-" + uuid.uuid4().hex
        options = ["-F", "none", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5",
                   "-o", "StrictHostKeyChecking=yes", "-o", f"UserKnownHostsFile={known_hosts}"]
        self.ssh = ["ssh.exe", "-T", "-p", str(port), *options]
        self.scp = ["scp.exe", "-P", str(port), *options]

    async def start(self, command, *options):
        return await asyncio.create_subprocess_exec(
            *self.ssh, *options, TARGET, command,
            stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
        )

    async def run(self, command, *options):
        proc = await self.start(command, *options)
        try:
            out, err = await asyncio.wait_for(proc.communicate(b""), timeout=45)
            if proc.returncode:
                raise RuntimeError(f"exit {proc.returncode}: {err.decode(errors='replace')[-500:]}")
            return out.decode().strip()
        finally:
            if proc.returncode is None:
                proc.kill()
                await proc.wait()

    def send(self, path):
        subprocess.run([*self.scp, path, f"{TARGET}:{self.work}/"], check=True, timeout=15)

    async def modules(self):
        with tempfile.TemporaryDirectory() as temp:
            self.send(compile_probe(temp))
        return json.loads(await self.run(f"^{self.work}/v2-modules.exe"))

    async def git(self):
        self.send(ROOT / "tests/v2-git.nu")
        return json.loads(await self.run(f"nu -n {self.work}/v2-git.nu {self.work}"))

    async def acp(self):
        # Fresh private test directory and explicit file auth store exclude any user account.
        child = await self.start(
            f"cd {self.work}; mkdir codex; $env.CODEX_HOME = '{self.work}/codex'; "
            "hide-env --ignore-errors OPENAI_API_KEY CODEX_API_KEY; "
            """'cli_auth_credentials_store = "file"' | save codex/config.toml; """
            "^C:/Core/apps/acp/codex-acp.exe"
        )

        async def call(request_id, method, params):
            req = dict(jsonrpc="2.0", id=request_id, method=method, params=params)
            child.stdin.write((json.dumps(req) + "\n").encode())
            await child.stdin.drain()
            while line := await asyncio.wait_for(child.stdout.readline(), timeout=25):
                response = json.loads(line)
                if response.get("id") == request_id:
                    return response
            raise RuntimeError(f"ACP closed before {method}, exit {await child.wait()}")

        try:
            init = (await call(1, "initialize", {"protocolVersion": 1, "clientCapabilities": {}}))["result"]
            agent = init["agentInfo"]
            if (init["protocolVersion"], agent["name"], agent["version"]) != (1, "codex-acp", "0.16.0"):
                raise ValueError("unexpected ACP identity")
            response = await call(2, "session/new", {"cwd": self.work.replace("/", "\\"), "mcpServers": []})
            if response.get("error", {}).get("code") != -32000 or not init["authMethods"]:
                raise ValueError("expected Authentication required")
            return dict(protocol=1, agent=agent, auth=[m["id"] for m in init["authMethods"]], sessionError=-32000)
        finally:
            child.stdin.close()
            # Win32 sshd can leave a stdio child waiting on an open pipe after EOF.
            cwd = self.work.replace("/", "\\") + "\\"
            await self.run(
                f"ps -l | where name == 'codex-acp.exe' and cwd == '{cwd}' "
                "| each {|p| kill --force $p.pid }"
            )
            try:
                await asyncio.wait_for(child.wait(), timeout=5)
            except TimeoutError:
                child.kill()
                await child.wait()

    async def remote(self):
        key = await self.run(
            f"cd {self.work}; ^C:/Windows/System32/OpenSSH/ssh-keygen.exe "
            "-q -t ed25519 -N '' -f client; open --raw client.pub"
        )
        host_key = asyncssh.generate_private_key("ssh-ed25519")
        pin = host_key.export_public_key().decode().strip()
        async with await build_server(asyncssh.import_public_key(key), host_key) as server:
            tunnel = f"127.0.0.1:2232:127.0.0.1:{server.get_port()}"
            output = await self.run(
                f"cd {self.work}; '[127.0.0.1]:2232 {pin}' | save hosts; "
                "^C:/Core/apps/ssh/ssh.exe -F none -T -o UserKnownHostsFile=hosts "
                "-o StrictHostKeyChecking=yes -o IdentitiesOnly=yes -o IdentityAgent=none "
                "-o BatchMode=yes -p 2232 -i client build@127.0.0.1 build-and-test",
                "-o", "ExitOnForwardFailure=yes", "-R", tunnel,
            )
            if output != "build-ok":
                raise ValueError("unexpected remote build result")
        return {"ssh": True, "target": "v2-modules.exe --test", "result": output}


async def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("-Port", type=int, default=2212)
    parser.add_argument("-KnownHosts", type=Path, required=True)
    parser.add_argument("-Only", choices=["git", "acp", "remote", "modules"])
    args = parser.parse_args()
    guest = Guest(args.Port, args.KnownHosts.resolve(strict=True))
    report = {}
    await guest.run(f"mkdir {guest.work}")
    try:
        for name in [args.Only] if args.Only else ["git", "acp", "remote", "modules"]:
            try:
                report[name] = await getattr(guest, name)()
            except Exception as exc:
                report[name] = {"failure": f"{type(exc).__name__}: {exc}"}
    finally:
        try:
            await guest.run(f"rm -r {guest.work}")
        except Exception as exc:
            report["cleanup"] = {"failure": str(exc)}
    print(json.dumps(report, indent=2))
    return int(any("failure" in item for item in report.values() if isinstance(item, dict)))


if __name__ == "__main__":
    raise SystemExit(asyncio.run(main()))


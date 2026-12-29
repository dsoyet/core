import {strict as assert} from "node:assert";

const revisions = "https://storage.googleapis.com/chromium-browser-snapshots/Win_x64/1783273/REVISIONS";
const revisionsSha256 = "87d9c27881084bd786bd23cce49424b42914b9e9c2131e049a430cb5a6ebe733";
const digest = body => new Bun.CryptoHasher("sha256").update(body).digest("hex");

export async function runChecks({tab, navigate, evaluate, call, events, poll, port, knownHosts, report}) {
    const guest = command => {
        const result = Bun.spawnSync(["ssh.exe", "-F", "none", "-p", port, "-o", "BatchMode=yes",
            "-o", "StrictHostKeyChecking=yes", "-o", "UserKnownHostsFile=" + knownHosts,
            "Administrator@127.0.0.1", command], {timeout:15000});
        assert.equal(result.exitCode, 0, "Guest download query failed");
        return result.stdout.toString().trim();
    };
    const id = crypto.randomUUID();
    const directory = "U:\\Downloads\\" + id;
    const denied = "C:\\Core\\denied-" + id;
    guest(`mkdir '${directory}'; mkdir '${denied}'`);
    const small = "Core download";
    guest(`echo '${small}' | save '${directory}\\repeat.txt'`);
    const large = "x".repeat(1048583);
    const server = Bun.serve({
        hostname:"127.0.0.1", port:0,
        fetch(req) {
            const path = new URL(req.url).pathname;
            if (path === "/") return new Response("<!doctype html><title>Downloads</title>",
                {headers:{"Content-Type":"text/html"}});
            if (path === "/slow") {
                return new Response(new ReadableStream({
                    async pull(controller) {
                        await Bun.sleep(100);
                        controller.enqueue(new Uint8Array(16384));
                    },
                }), {headers:{"Content-Type":"application/octet-stream"}});
            }
            if (path === "/small" || path === "/large") {
                return new Response(path === "/small" ? small : large, {headers:{"Content-Type":"application/octet-stream"}});
            }
            return new Response("", {status:404});
        },
    });
    const origin = "http://10.0.2.2:" + server.port;
    report.downloads = {};
    async function download(name, path, filename, expectedHash, expectedName = filename) {
        await tab(name, async () => {
            const secure = path === revisions;
            const url = secure ? revisions : origin + path;
            const folder = name === "denied" ? denied : directory;
            const record = report.downloads[name] = {url, folder, filename};
            await navigate(secure ? revisions : origin + "/");
            await call("Browser.setDownloadBehavior", {behavior:"allow", downloadPath:folder, eventsEnabled:true});
            delete report.fileError;
            await call("Tracing.start", {categories:"-*,download", transferMode:"ReportEvents"});
            try {
                await evaluate(`(() => {
                    const a = document.createElement("a");
                    a.href = ${JSON.stringify(url)};
                    a.download = ${JSON.stringify(filename)};
                    a.click();
                })()`);
                const {params} = await poll(() => events.find(e => e.method === "Browser.downloadWillBegin" &&
                    e.params.url === url));
                record.guid = params.guid;
                assert.equal(params.suggestedFilename, filename);
                const progress = () => events.filter(e => e.method === "Browser.downloadProgress" &&
                    e.params.guid === params.guid).map(e => e.params);
                if (name === "cancel") {
                    const started = await poll(() => progress().find(e => e.state !== "inProgress" || e.receivedBytes > 0));
                    assert.equal(started.state, "inProgress", "Download interrupted before cancellation");
                    await call("Browser.cancelDownload", {guid:params.guid});
                    record.cancelSent = true;
                }
                const final = await poll(() => progress().find(e => e.state !== "inProgress"));
                Object.assign(record, {state:final.state, bytes:final.receivedBytes,
                    peakBytes:Math.max(...progress().map(p => p.receivedBytes))});
            } finally {
                await call("Tracing.end");
                await poll(() => events.some(e => e.method === "Tracing.tracingComplete"));
                record.error = report.fileError;
            }
            const target = folder + "\\" + expectedName;
            if (name === "cancel" || name === "denied") {
                assert.equal(record.state, "canceled");
                if (name === "denied") assert.equal(record.error?.interrupt_reason, "FILE_ACCESS_DENIED");
                if (name === "cancel" && record.error) {
                    assert.equal(record.error.interrupt_reason, "USER_CANCELED", "File failure raced with cancellation");
                }
                assert.equal(guest(`ls -a '${folder}' | where name =~ '${filename}' | length`), "0");
                return;
            }
            assert.equal(record.state, "completed");
            const hash = file => guest(`open --raw '${file}' | hash sha256`);
            record.sha256 = hash(target);
            assert.equal(record.sha256, expectedHash);
            if (name === "conflict") assert.equal(hash(folder + "\\" + filename), digest(small));
            if (secure) {
                const zone = guest(`cmd.exe /d /c 'more <${target}:Zone.Identifier'`);
                assert.match(zone, /^ZoneId=3\s*$/m);
                record.zone = 3;
            }
        });
    }
    try {
        await download("small", "/small", "core.txt", digest(small));
        await download("large", "/large", "中文.txt", digest(large));
        await download("conflict", "/large", "repeat.txt", digest(large), "repeat (1).txt");
        await download("secure", revisions, "revisions.txt", revisionsSha256);
        await download("cancel", "/slow", "cancel.txt");
        await download("denied", "/small", "denied.txt");
    } finally {
        server.stop(true);
    }
}

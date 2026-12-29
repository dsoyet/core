import {strict as assert} from "node:assert";

const revisions = "https://storage.googleapis.com/chromium-browser-snapshots/Win_x64/1783273/REVISIONS";
const revisionsSha256 = "87d9c27881084bd786bd23cce49424b42914b9e9c2131e049a430cb5a6ebe733";
const digest = body => new Bun.CryptoHasher("sha256").update(body).digest("hex");

export async function runChecks({suite, fixture, tab, navigate, evaluate, call, events, poll, port, knownHosts, report}) {
    const guest = command => {
        const result = Bun.spawnSync(["ssh.exe", "-F", "none", "-p", port, "-o", "BatchMode=yes",
            "-o", "StrictHostKeyChecking=yes", "-o", "UserKnownHostsFile=" + knownHosts,
            "Administrator@127.0.0.1", command], {timeout:15000});
        assert.equal(result.exitCode, 0, "Guest download query failed");
        return result.stdout.toString().trim();
    };
    const collision = suite === "collision";
    const id = collision ? fixture : crypto.randomUUID();
    const directory = "U:\\Downloads\\" + id;
    const denied = "C:\\Core\\denied-" + id;
    if (!collision) guest(`mkdir '${directory}'; mkdir '${denied}'`);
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
    // CDP "allow" delegates filename selection to DevTools. It never asks
    // ChromeDownloadManagerDelegate to reserve a unique final pathname.
    report.defaultFilenameConflict = collision ? {tested:false} : {tested:false, reason:"CDP overrides the target path"};
    const hash = file => guest(`open --raw '${file}' | hash sha256`);
    async function download(name, path, filename, expectedHash) {
        await tab(name, async () => {
            const secure = path === revisions;
            const url = secure ? revisions : origin + path;
            const folder = name === "denied" ? denied : directory;
            const record = report.downloads[name] = {url, folder, filename};
            const target = folder + "\\" + filename;
            if (collision || name === "explicitCollision") {
                record.beforeSha256 = hash(target);
                assert.equal(record.beforeSha256, digest(small));
            }
            if (collision) {
                // Read the effective prefs. Never set policy, drive a picker or
                // fall back to a DevTools-supplied download directory.
                await navigate("chrome://settings/downloads");
                const [location, prompt] = await evaluate(`Promise.all(
                    ["download.default_directory", "download.prompt_for_download"].map(
                        key => new Promise(resolve => chrome.settingsPrivate.getPref(key, resolve))))`);
                assert.equal(location.value, directory);
                assert.equal(prompt.value, false);
                assert(!location.controlledBy && !prompt.controlledBy, "Managed download preferences");
                record.numbered = target.replace(/\.txt$/, " (1).txt");
                assert.equal(guest(`'${record.numbered}' | path exists`), "false");
                report.defaultFilenameConflict.directory = location.value;
                report.defaultFilenameConflict.prompt = prompt.value;
            }
            await navigate(secure ? revisions : origin + "/");
            await call("Browser.setDownloadBehavior", collision ? {behavior:"default", eventsEnabled:true} :
                {behavior:"allow", downloadPath:folder, eventsEnabled:true});
            delete report.fileError;
            report.fileErrors = record.errors = [];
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
                if (collision) report.defaultFilenameConflict.tested = true;
                assert.equal(params.suggestedFilename, filename);
                const progress = () => events.filter(e => e.method === "Browser.downloadProgress" &&
                    e.params.guid === params.guid).map(e => e.params);
                if (name === "cancel") {
                    const started = await poll(() => {
                        const history = progress();
                        assert(history.every(e => e.state === "inProgress"), "Download ended before cancellation");
                        const latest = history.at(-1);
                        return latest?.receivedBytes > 0 && latest;
                    });
                    record.cancelAtBytes = started.receivedBytes;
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
                delete report.fileErrors;
            }
            assert(!record.errors.some(e => e.operation === "MoveWinVosDownloadRollback"), "Download rollback failed");
            if (collision || name === "explicitCollision") {
                record.afterSha256 = hash(target);
                assert.equal(record.afterSha256, record.beforeSha256, "Pre-existing destination changed");
                if (collision) {
                    assert.equal(record.state, "completed");
                    record.sha256 = hash(record.numbered);
                    assert.equal(record.sha256, expectedHash);
                    return;
                }
                assert.equal(record.state, "canceled");
                // ERROR_FILE_EXISTS, ERROR_ALREADY_EXISTS or COPYENGINE_E_ALREADY_EXISTS_NORMAL.
                const hr = Number(record.error?.os_error) >>> 0;
                assert([0x80070050, 0x800700b7, 0x80270029].includes(hr),
                    "No explicit destination collision error");
                return;
            }
            if (name === "cancel" || name === "denied") {
                assert.equal(record.state, "canceled");
                if (name === "denied") assert.equal(record.error?.interrupt_reason, "FILE_ACCESS_DENIED");
                if (name === "cancel") {
                    assert(record.cancelSent && record.cancelAtBytes > 0);
                    assert(record.errors.every(e => e.interrupt_reason === "USER_CANCELED" && e.net_error == null),
                        "File or network failure raced with cancellation");
                }
                assert.equal(guest(`ls -a '${folder}' | where name =~ '${filename}' | length`), "0");
                return;
            }
            assert.equal(record.state, "completed");
            record.sha256 = hash(target);
            assert.equal(record.sha256, expectedHash);
            if (secure) {
                const zone = guest(`cmd.exe /d /c 'findstr.exe /r "." <"${target}:Zone.Identifier"'`);
                const lines = zone.split(/\r?\n/).map(line => line.trim());
                assert.deepEqual(lines.filter(line => line.startsWith("[")), ["[ZoneTransfer]"]);
                assert.equal(lines[0], "[ZoneTransfer]");
                assert.deepEqual(lines.filter(line => /^ZoneId\s*=/i.test(line)), ["ZoneId=3"]);
                record.zone = 3;
            }
        });
    }
    try {
        if (collision) {
            await download("defaultCollision", "/large", "repeat.txt", digest(large));
            return;
        }
        await download("small", "/small", "core.txt", digest(small));
        await download("large", "/large", "中文.txt", digest(large));
        await download("explicitCollision", "/large", "repeat.txt");
        await download("secure", revisions, "revisions.txt", revisionsSha256);
        await download("cancel", "/slow", "cancel.txt");
        await download("denied", "/small", "denied.txt");
    } finally {
        server.stop(true);
    }
}

// Run on an isolated test clone with loopback SSH forwarding 9223 -> 9222.
import {join} from "node:path";
import {strict as assert} from "node:assert";

const [, , pid, dir, port, knownHosts, suite = "full", fixture] = Bun.argv;
const ltsc = port === "2216";
assert(dir && /^[1-9][0-9]*$/.test(pid), "Expected QEMU PID and run directory");
const report = {suite, passed: false, failures: []};
const save = () => Bun.write(join(dir, "browser.json"), JSON.stringify(report, null, 2));
const origin = "http://127.0.0.1:9223";
const app = "file:///C:/Core/apps/browser-test.html";
const pending = new Map();
const events = [];
let ws;
let id = 0;

async function version() {
    const res = await fetch(origin + "/json/version", {signal: AbortSignal.timeout(2000)});
    return res.json();
}

async function poll(fn, ms = 12000) {
    const end = Date.now() + ms;
    do {
        const done = await fn();
        if (done) return done;
        await Bun.sleep(200);
    } while (Date.now() < end);
    throw Error("Timeout waiting for " + fn);
}

async function connect() {
    const {webSocketDebuggerUrl} = await poll(() => version().catch(() => false), 45000);
    const path = new URL(webSocketDebuggerUrl).pathname;
    assert(/^\/devtools\/browser\/[\w-]+$/.test(path));
    ws = new WebSocket("ws://127.0.0.1:9223" + path);
    ws.onmessage = e => {
        const msg = JSON.parse(e.data);
        if (msg.id) pending.get(msg.id)?.(msg);
        else if (msg.method === "Tracing.dataCollected") {
            for (const entry of msg.params.value) {
                if (entry.name === "DownloadFileError") {
                    // BaseFile logs either file_error or a flat operation/net_error.
                    report.fileError = entry.args?.file_error ?? entry.args ?? {};
                    report.fileErrors?.push(report.fileError);
                }
            }
        }
        else if (["Network.responseReceived", "Page.loadEventFired", "Browser.downloadProgress",
            "Browser.downloadWillBegin", "Network.webSocketFrameReceived", "Network.loadingFailed", "Tracing.tracingComplete"].includes(msg.method)) events.push(msg);
    };
    ws.onclose = () => {
        for (const reject of pending.values()) reject({error: {message: "Connection closed"}});
    };
    await poll(() => ws.readyState === WebSocket.OPEN, 4000);
}

function call(method, params = {}, sessionId) {
    assert.equal(ws.readyState, WebSocket.OPEN);
    return new Promise((resolve, reject) => {
        const key = ++id;
        const timer = setTimeout(() => {
            pending.delete(key);
            const detail = params.expression?.slice(0, 70) ?? params.url ?? "";
            reject(Error(method + " timed out " + detail.trim()));
        }, 18000);
        pending.set(key, msg => {
            pending.delete(key);
            clearTimeout(timer);
            if (msg.error) reject(Error(method + " " + msg.error.message));
            else resolve(msg.result);
        });
        ws.send(JSON.stringify({id: key, method, params, sessionId}));
    });
}

async function check(name, fn) {
    console.log("Chromium", name);
    try {
        report[name] = await fn() ?? true;
    } catch (e) {
        report.failures.push({name, error: e.message});
        console.error(name, e.message);
    }
    await save();
}

let page;
let session, tabId;
async function openTab() {
    const {targetId} = await call("Target.createTarget", {url: "about:blank"});
    const hasTarget = async () => (await call("Target.getTargets")).targetInfos.some(t => t.targetId === targetId);
    assert(await hasTarget());
    tabId = targetId;
    session = (await call("Target.attachToTarget", {targetId, flatten: true})).sessionId;
    page = (method, args) => call(method, args, session);
    await page("Network.enable");
    await page("Page.enable");
    return async () => {
        await call("Target.closeTarget", {targetId});
        await poll(async () => !(await hasTarget()), 4000);
    };
}

// Keep each renderer independent. A blocked GPU context must not mask HTTPS or CDP.
async function tab(name, fn) {
    await check(name, async () => {
        const close = await openTab();
        try {
            return await fn();
        } finally {
            try {
                await close();
                report.closedTabs.push(name);
            } catch (e) {
                report.failures.push({name: name + "Close", error:e.message});
            }
        }
    });
}

async function evaluate(expression) {
    const {result, exceptionDetails} = await page("Runtime.evaluate",
        {expression, returnByValue: true, awaitPromise: true, userGesture: true});
    if (exceptionDetails) throw Error(exceptionDetails.exception?.description ?? exceptionDetails.text);
    return result.value;
}

async function navigate(url) {
    events.length = 0;
    const {errorText} = await page("Page.navigate", {url});
    if (errorText) throw Error(errorText);
    await poll(() => events.some(e => e.sessionId === session && e.method === "Page.loadEventFired"));
    assert.equal(await evaluate("location.href"), url);
}

const software = /swiftshader|warp\b|llvmpipe|basic render|software rasterizer/i;
async function triangle(api) {
    await navigate(app + "?" + api);
    await page("Page.bringToFront");
    report[api] = await evaluate(`animate("${api}")`);
    const gpu = Bun.spawn(["pwsh", "-NoProfile", "-Command",
        `@(./tests/engines.ps1 -Target ${pid} -Seconds 4) | ConvertTo-Json -AsArray -Compress`],
        {stdout: "pipe"});
    const samples = [];
    for (let i = 0; i < 24; i++) {
        await Bun.sleep(180);
        // With just the "pattern" argument, screen.exe reads a grid without injecting input.
        const p = Bun.spawnSync([join(dir, "screen.exe"), pid, "pattern", ...(ltsc ? ["unified", "0"] : [])]);
        samples.push(p.stdout.toString().trim());
    }
    const proof = report[api] = await evaluate("proof");
    proof.host = samples;
    proof.activity = JSON.parse((await gpu.stdout.text()).trim() || "[]");
    if (port === "2213") {
        const capture = Bun.spawnSync(["pwsh", "-NoProfile", "-File", "tests/v2-window.ps1",
            "-Test", "-Capture", api + "-host"]);
        assert.equal(capture.exitCode, 0, "Missing host client capture");
    }
    const {data} = await page("Page.captureScreenshot", {format: "png"});
    const png = Buffer.from(data, "base64");
    assert.equal(png.readUInt32BE(), 0x89504e47);
    await Bun.write(join(dir, api + ".png"), png);
    assert(!proof.error, proof.error);
    for (const i of [0, 1]) {
        const frame = proof.samples.find(s => s.i === i);
        assert(frame, "Missing dynamic frame " + i);
        assert.deepEqual(frame.center, i ? [0,0,255,255] : [255,0,0,255]);
        assert.deepEqual(frame.corner, [0,0,0,255]);
        if (api === "webgpu") {
            assert.deepEqual(frame.second, i ? [255,0,0,255] : [0,0,255,255]);
            assert.deepEqual(frame.secondCorner, [0,0,0,255]);
        }
    }
    if (api === "webgpu") {
        proof.release = await evaluate("stopGraphics()");
        assert.equal(proof.release, "destroyed");
        assert.deepEqual(proof.compute, [1,0,0,1,0,0,1,1]);
        assert(samples.some(s => /p24=0000ff\b.*p64=ff0000\b/.test(s)) &&
               samples.some(s => /p24=ff0000\b.*p64=0000ff\b/.test(s)),
               "Missing opposite red and blue host pixels from the two canvases");
        assert(proof.adapter && proof.adapter.isFallbackAdapter === false && proof.maxTextureDimension2D > 0);
        assert(!software.test(JSON.stringify(proof.adapter)));
        assert(report.dawn?.some(d => d.status === "Available" && /D3D12|Vulkan/i.test(d.adapter) &&
            !software.test(d.adapter) && !d.adapter.includes("<CPU>")), "No available hardware Dawn backend");
    } else {
        assert(proof.renderer && !software.test(proof.renderer), "Unconfirmed hardware renderer");
        assert(samples.some(s => /p44=0000ff\b/.test(s)) && samples.some(s => /p44=ff0000\b/.test(s)),
            "Missing physical red and blue center pixels");
    }
    assert(proof.activity.some(s => s.percent > 0), "Missing QEMU GPU activity");
    return proof;
}

function guestModules() {
    if (ltsc) {
        const scan = Bun.spawnSync(["ssh.exe", "-F", "none", "-p", port, "-o", "BatchMode=yes",
            "-o", "StrictHostKeyChecking=yes", "-o", "UserKnownHostsFile=" + knownHosts,
            "coreadmin@127.0.0.1", "C:\\Core\\modules.exe"]);
        assert.equal(scan.exitCode, 0, "LTSC module inventory failed");
        return JSON.parse(scan.stdout.toString());
    }
    const scan = Bun.spawnSync(["uv", "run", "--no-project", "tests/v2-dev.py",
        "-Port", port, "-KnownHosts", knownHosts, "-Only", "modules"]);
    assert.equal(scan.exitCode, 0, "Guest module inventory failed");
    return JSON.parse(scan.stdout.toString()).modules;
}

async function closeBrowser() {
    await call("Browser.close");
    await poll(() => version().then(() => false, () => true));
}

async function run() {
    await connect();
    report.version = await call("Browser.getVersion");
    const pin = await Bun.file("config/v2-chromium.json").json();
    assert.equal(report.version.product, "Chrome/" + pin.version);
    const info = await call("SystemInfo.getInfo");
    if (suite === "collision") assert.match(fixture, /^[a-f0-9]{32}$/);
    const profile = ltsc ? "D:\\Chromium" : suite === "collision" ? "U:\\Chromium-" + fixture : "U:\\Chromium";
    assert.equal(info.commandLine.match(/--user-data-dir="?([^"\s]+)(?:"|\s|$)/i)?.[1].toLowerCase(),
        profile.toLowerCase(), "Unexpected Chromium profile");
    assert(!/--(?:no-sandbox|disable-\S*sandbox|ignore-certificate-errors|enable-unsafe-webgpu|allow-third-party-modules|disable-dawn-features=\S*adapter_blocklist)/i.test(info.commandLine));
    report.closedTabs = [];
    if (suite !== "full") {
        assert.equal(port, "2213");
        try {
            const {runChecks} = suite === "downloads" || suite === "collision" ?
                await import("./v26-downloads.js") : await import("./v26-network.js");
            await runChecks({suite, fixture, report, check, tab, evaluate, navigate, call, poll, events, guestModules,
                port, knownHosts, page: (...args) => page(...args)});
        } finally {
            await check("browserClose", closeBrowser);
        }
        return;
    }
    await check("gpu", async () => {
        const {devices, auxAttributes, featureStatus} = info.gpu;
        const {glRenderer, sandboxed} = auxAttributes;
        report.gpu = {devices, glRenderer, sandboxed, featureStatus,
            processes: (await call("SystemInfo.getProcessInfo")).processInfo.filter(p => /^gpu$/i.test(p.type))};
        assert(report.gpu.processes.length && sandboxed, "Missing sandboxed GPU process");
        assert(glRenderer && !software.test(glRenderer), "Unexpected ANGLE renderer");
        assert.match(featureStatus.gpu_compositing, /^enabled/);
        return report.gpu;
    });
    await tab("gpuPage", async () => {
        const {windowId} = await call("Browser.getWindowForTarget", {targetId: tabId});
        await call("Browser.setWindowBounds", {windowId, bounds: {windowState: "maximized"}});
        await navigate("chrome://gpu/");
        const lines = await poll(async () => {
            const lines = await evaluate(`(document.querySelector("info-view")?.shadowRoot
                ?.querySelector("#content")?.innerText ?? "").split("\\n").map(s => s.trim()).filter(Boolean)`);
            return lines.includes("[WebGPU Status]") && lines;
        });
        report.dawn = [];
        if (ltsc) report.diagnostics = lines.filter(s =>
            /D3D12CreateDevice|0x887a|adapter.*(failed|blocked)|WebGPU.*(disabled|unavailable)/i.test(s));
        for (const [i, line] of lines.entries()) {
            if (line === "[WebGPU Status]") report.dawn.push({adapter: lines[i-1], status: lines[i+1]});
        }
        const flags = lines.filter(s => /^(WebGL:|WebGPU:|Compositing:|Skia Backend|GL_RENDERER|ANGLE commit)/.test(s));
        report.gpuPage = flags;
        for (const key of ["WebGL", "WebGPU", "Compositing"]) {
            assert(flags.includes(key + ": Hardware accelerated"), key + " hardware acceleration missing");
        }
        return flags;
    });
    await tab("local", async () => {
        await navigate(app);
        const response = await poll(() => events.find(e => e.sessionId === session &&
            e.method === "Network.responseReceived" && e.params.response.url === app));
        assert.equal(response.params.type, "Document");
        const wasm = await evaluate(`(async () => {
            const {instance} = await WebAssembly.instantiate(Uint8Array.of(
                0,97,115,109,1,0,0,0,1,5,1,96,0,1,127,3,2,1,0,
                7,5,1,1,102,0,0,10,6,1,4,0,65,42,11));
            return instance.exports.f();
        })()`);
        assert.equal(wasm, 42);
        await evaluate('document.querySelector("#entry").focus()');
        await page("Input.insertText", {text: "Core 中文"});
        assert.equal(await evaluate('document.querySelector("#entry").value'), "Core 中文");
        assert.equal(await evaluate('getComputedStyle(document.body).margin'), "0px");
        const {data} = await page("Page.captureScreenshot", {format:"png"});
        await Bun.write(join(dir, "browser-input.png"), Buffer.from(data, "base64"));
        return {wasm, input: true, css: true, networkEvent: response.method};
    });
    await tab("download", async () => {
        await navigate(app);
        await call("Browser.setDownloadBehavior", ltsc ? {behavior: "default", eventsEnabled: true} :
            {behavior: "allowAndName", downloadPath: "U:\\Downloads", eventsEnabled: true});
        await call("Tracing.start", {categories: "-*,download", transferMode: "ReportEvents"});
        try {
            await evaluate('document.querySelector("#save").click()');
            const start = await poll(() => events.find(e => e.method === "Browser.downloadWillBegin" &&
                e.params.suggestedFilename === "core-test.txt"));
            const {guid} = start.params;
            assert(/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(guid));
            const download = report.download = {guid};
            try {
                await poll(() => {
                    const last = events.findLast(e => e.method === "Browser.downloadProgress" && e.params.guid === guid);
                    if (!last) return false;
                    const {state, receivedBytes, totalBytes} = last.params;
                    Object.assign(download, {state, receivedBytes, totalBytes});
                    return state !== "inProgress";
                }, 18000);
                assert.equal(download.state, "completed");
                assert.equal(download.receivedBytes, 13);
            } catch (error) {
                await save();
                await navigate("chrome://downloads/");
                download.details = await poll(() => evaluate(`(() => {
                    const items = document.querySelector("downloads-manager")?.items_;
                    const data = items?.find(i => i.fileName === "${guid}" || i.filePath?.endsWith("${guid}"));
                    if (!data) return null;
                    const {state, lastReasonText, progressStatusText, percent, dangerType, isInsecure} = data;
                    return {state, lastReasonText, progressStatusText, percent, dangerType, isInsecure};
                })()`), 3000).catch(() => null);
                throw error;
            }
            return download;
        } finally {
            await call("Tracing.end");
        }
    });
    await tab("https", async () => {
        const site = "https://example.com/";
        await navigate(site);
        const response = events.find(e => e.method === "Network.responseReceived" && e.params.response.url === site)?.params.response;
        assert(response && response.status === 200 && response.securityState === "secure");
        return {status: response.status, protocol: response.securityDetails.protocol};
    });
    for (const api of ["webgpu", "webgl2"]) await tab(api, () => triangle(api));
    await tab("webgl", async () => {
        await navigate(app);
        assert(await evaluate('!!document.createElement("canvas").getContext("webgl")'), "No WebGL context");
    });
    if (port && knownHosts) await check("gpuPolicy", async () => {
        const gpu = (await call("SystemInfo.getProcessInfo")).processInfo.find(p => /^gpu$/i.test(p.type));
        assert(gpu, "No current GPU process");
        const modules = guestModules();
        if (ltsc) report.windowsStorage = modules.some(p => p.modules.some(m => /^windows\.storage\.dll$/i.test(m)));
        report.networkCapabilities = modules.filter(p => p.networkCaps).map(({pid, networkCaps}) => ({pid, ...networkCaps}));
        const item = modules.find(p => p.pid === gpu.id);
        assert(item && item.name.toLowerCase() === "chrome.exe", "GPU PID changed during module inventory");
        item.modules = item.modules.filter(name => /^(?:venera_|d3d|dxgi|vulkan|libEGL|libGLES)/i.test(name));
        return item;
    });
    await check("browserClose", closeBrowser);
}

try {
    await run();
    report.passed = !report.failures.length;
} catch (e) {
    report.failures.push({name:"cdp", error:e.message});
    console.error(e);
} finally {
    ws?.close();
    await save();
    if (!report.passed) process.exitCode = 1;
}

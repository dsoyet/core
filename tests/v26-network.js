import {strict as assert} from "node:assert";
import {isIPv4} from "node:net";

const networkSid = "S-1-15-2-2410690078-2383460683-191847518-3154364728-1664738582-1953602424-948841503";

// The only local server listens on host loopback. QEMU user networking
// exposes that endpoint at the gateway IP from this disposable guest.
export async function runChecks(context) {
    const {suite, check, tab, evaluate, navigate, poll, events, guestModules, page} = context;
    const nonce = crypto.randomUUID();
    const server = Bun.serve({
        hostname: "127.0.0.1", port: 0,
        fetch(req, server) {
            const path = new URL(req.url).pathname;
            if (path === "/ws" && server.upgrade(req)) return;
            if (path === "/") return new Response("<!doctype html><title>Core</title>",
                {headers: {"Content-Type":"text/html", "Cache-Control":"no-store"}});
            return new Response("", {status:404});
        },
        websocket: {message(ws, message) { if (message === nonce) ws.send(nonce); }},
    });
    const origin = "http://10.0.2.2:" + server.port;
    const response = (url, type) => poll(() => events.find(e => e.method === "Network.responseReceived" &&
        e.params.type === type && e.params.response.url === url)?.params.response);
    try {
        assert.equal(suite, "network");
        await tab("http", async () => {
            const url = origin + "/";
            await navigate(url);
            const {status, protocol} = await response(url, "Document");
            assert.equal(status, 200);
            assert.equal(await evaluate("document.title"), "Core");
            return {status, protocol, url};
        });
        await tab("websocket", async () => {
            await navigate(origin + "/");
            const echo = await evaluate(`new Promise((resolve,reject) => {
                const socket = new WebSocket("ws://" + location.host + "/ws");
                socket.onopen = () => socket.send("${nonce}");
                socket.onerror = () => reject(Error("WebSocket failed"));
                socket.onmessage = event => { socket.close(); resolve(event.data); };
            })`);
            assert.equal(echo, nonce);
            await poll(() => events.some(e => e.method === "Network.webSocketFrameReceived" &&
                e.params.response.payloadData === nonce));
            return {echo, frameReceived:true};
        });
        await tab("https", async () => {
            const url = "https://example.com/";
            await page("Network.setCacheDisabled", {cacheDisabled:true});
            await navigate(url);
            const {status, remoteIPAddress, securityDetails, securityState, protocol} = await response(url, "Document");
            assert.equal(status, 200);
            assert.equal(securityState, "secure");
            assert(isIPv4(remoteIPAddress), "Expected an IPv4 network response");
            assert.equal(await evaluate('fetch(location.href, {cache:"no-store"}).then(r => r.status)'), 200);
            const fetch = await response(url, "Fetch");
            assert.equal(fetch.securityState, "secure");
            assert.equal(fetch.status, 200);
            return {url, status, remoteIPAddress, protocol, tls:securityDetails.protocol, fetch:fetch.status};
        });
        for (const [name, url, error] of [
            ["invalidCertificate", "https://expired.badssl.com/", "net::ERR_CERT_DATE_INVALID"],
            ["invalidName", "https://" + nonce + ".invalid/", "net::ERR_NAME_NOT_RESOLVED"],
        ]) {
            await tab(name, async () => {
                const {errorText} = await page("Page.navigate", {url});
                assert.equal(errorText, error);
                await poll(() => events.some(e => e.method === "Network.loadingFailed" &&
                    e.params.type === "Document" && e.params.errorText === error));
                return {url, errorText};
            });
        }
        await check("networkSandbox", async () => {
            const service = guestModules().find(p => p.networkCaps?.packageSid === networkSid);
            assert(service, "Missing Chrome Network Service sandbox token");
            const {pid, networkCaps} = service;
            assert.equal(networkCaps.internetClient, 1);
            assert.equal(networkCaps.privateNetwork, 1);
            assert(networkCaps.integrity <= 4096, "Expected low integrity or lower");
            return {pid, ...networkCaps};
        });
    } finally {
        server.stop(true);
    }
}

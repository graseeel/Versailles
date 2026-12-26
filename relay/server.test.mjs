// Run with: node --test. GitHub is always a fake here; nothing leaves this machine.
import assert from "node:assert/strict";
import { once } from "node:events";
import { request as httpRequest } from "node:http";
import { test } from "node:test";
import { createQuota, createRelay, makeIssue } from "./server.mjs";

const TOKEN = "test-key-that-must-not-leak";
const entry = (fields = {}) => ({ occurredAt: "2026-12-22T10:00:00Z", appVersion: "0.1.1", area: "planner", code: "planner.timeout", message: "Request timed out", ...fields });
const report = (fields = {}) => ({
  schemaVersion: 1,
  createdAt: "2026-12-22T10:05:00Z",
  environment: { appVersion: "0.1.1", systemName: "Version_27.3.0__Build_26D60_", systemVersion: "27.3.0", localeIdentifier: "pt_BR", macModel: "Mac16,1" },
  errors: [entry()],
  comment: "Pedi para abrir o calendário",
  logAttachment: { filename: "versailles-errors.log", mediaType: "application/x-ndjson", text: `${JSON.stringify(entry())}\n` },
  ...fields,
});

async function start(t, { github, perPerson = 5, perDay = 50, ...options } = {}) {
  const calls = [];
  const logs = [];
  const fetchFake = async (url, init) => {
    calls.push({ url, init, issue: JSON.parse(init.body) });
    return github ? github(init) : Response.json({ number: 62 }, { status: 201 });
  };
  const relay = createRelay({ token: TOKEN, takeQuota: createQuota({ perPerson, perDay }), fetch: fetchFake, log: (line) => logs.push(line), ...options });
  relay.listen(0, "127.0.0.1");
  await once(relay, "listening");
  t.after(() => { relay.closeAllConnections(); relay.close(); });
  const url = `http://127.0.0.1:${relay.address().port}/`;
  const send = (body = report(), { headers = {}, ...init } = {}) =>
    fetch(url, { method: "POST", headers: { "Content-Type": "application/json", ...headers }, body: typeof body === "object" && !(body instanceof Uint8Array) && !(body instanceof ReadableStream) ? JSON.stringify(body) : body, ...init });
  return { url, send, calls, logs };
}

test("a valid report becomes one issue and the receipt the app expects", async (t) => {
  const { send, calls, logs } = await start(t);
  const response = await send();
  assert.equal(response.status, 201);
  assert.deepEqual(await response.json(), { reference: "issue-62", issueURL: "https://github.com/graseeel/Versailles/issues/62" });
  assert.equal(calls.length, 1);
  assert.equal(calls[0].url, "https://api.github.com/repos/graseeel/Versailles/issues");
  assert.equal(calls[0].init.headers.Authorization, `Bearer ${TOKEN}`);
  assert.equal(calls[0].issue.title, "Relato de falha no app 0.1.1 (planner)");
  assert.match(calls[0].issue.body, /Pedi para abrir o calendário/);
  assert.deepEqual(logs, []);
});

test("optional fields may be absent", async (t) => {
  const { send, calls } = await start(t);
  const { comment, logAttachment, ...minimal } = report({ errors: [] });
  delete minimal.environment.macModel;
  assert.equal((await send(minimal)).status, 201);
  assert.equal(calls[0].issue.title, "Relato de falha no app 0.1.1");
});

test("the listening goes along as numbers and kinds, and nothing else", async (t) => {
  const { send, calls } = await start(t);
  const voice = { appleModel: "reserved", recognizerFailures: 2, noise: 0.0012, minimum: 0.0036, loudestVoice: 0.02, microphone: "bluetooth", sampleRate: 24000, channels: 1 };
  assert.equal((await send(report({ voice }))).status, 201);
  assert.match(calls[0].issue.body, /"microphone": "bluetooth"/);
  assert.equal((await send(report({ voice: { appleModel: "missing", recognizerFailures: 0 } }))).status, 201);
  // Windows has no Apple speech model: voice goes without `appleModel`.
  assert.equal((await send(report({ voice: { recognizerFailures: 1, microphone: "usb", sampleRate: 16000, channels: 1 } }))).status, 201);
  for (const wrong of [{ ...voice, microphone: "AirPods" }, { ...voice, heard: "abre o banco" }, { ...voice, noise: "0.1" }, { ...voice, noise: 2 }, { noise: 0.1 }]) {
    assert.equal((await send(report({ voice: wrong }))).status, 400);
  }
  assert.equal(calls.length, 3);
});

test("anything outside the exact shape is refused and never reaches GitHub", async (t) => {
  const { send, calls } = await start(t);
  const { createdAt, ...missing } = report();
  const environment = report().environment;
  const wrong = [
    missing, [], "null", "{", "",
    report({ extra: 1 }), report({ schemaVersion: 2 }), report({ schemaVersion: "1" }), report({ createdAt: "yesterday" }),
    report({ comment: null }), report({ comment: 3 }), report({ comment: "a".repeat(8_001) }),
    report({ environment: { ...environment, serial: "X" } }), report({ environment: { ...environment, macModel: "C02XYZ" } }),
    report({ environment: { ...environment, appVersion: "@someone" } }),
    report({ errors: {} }), report({ errors: Array(21).fill(entry()) }), report({ errors: [entry({ area: "x" })] }),
    report({ errors: [entry({ extra: 1 })] }), report({ errors: [entry({ code: "a b" })] }),
    report({ logAttachment: { ...report().logAttachment, filename: "x" } }),
    report({ logAttachment: { ...report().logAttachment, text: "not json\n" } }),
    report({ logAttachment: { ...report().logAttachment, text: `${JSON.stringify(entry({ extra: 1 }))}\n` } }),
    JSON.stringify(report()).replace("{", '{"__proto__":{},'),
    Buffer.from(JSON.stringify(report({ comment: "\xff" })), "latin1"), // not UTF-8
  ];
  for (const body of wrong) {
    const response = await send(body);
    assert.equal(response.status, 400, JSON.stringify(body)?.slice(0, 120));
    assert.deepEqual(await response.json(), { error: "Relato inválido." });
  }
  assert.equal(calls.length, 0);
});

test("method, type and size have their own answers", async (t) => {
  const { url, send, calls } = await start(t);
  const get = await fetch(url);
  assert.equal(get.status, 405);
  assert.equal(get.headers.get("allow"), "POST");
  assert.equal((await fetch(`${url}.well-known/guara-liveness`)).status, 405);
  assert.equal((await send("{}", { headers: { "Content-Type": "text/plain" } })).status, 415);
  assert.equal((await send("{}", { headers: { "Content-Type": "application/jsonx" } })).status, 415);
  assert.equal((await send(" ".repeat(256 * 1024 + 1))).status, 413);
  // No Content-Length at all: only counting while reading can catch it.
  const chunk = new Uint8Array(64 * 1024).fill(32);
  let left = 128;
  const stream = new ReadableStream({ pull: (c) => (left-- > 0 ? c.enqueue(chunk) : c.close()) });
  assert.equal((await send(stream, { duplex: "half" })).status, 413);
  // The answer must arrive even while the sender is still in the middle of the body.
  const slow = httpRequest(url, { method: "POST", headers: { "Content-Type": "application/json", "Content-Length": 1024 * 1024 } });
  slow.on("error", () => {});
  slow.write(Buffer.alloc(300 * 1024, 32));
  const [early] = await once(slow, "response", { signal: AbortSignal.timeout(3_000) });
  assert.equal(early.statusCode, 413);
  slow.destroy();
  const padded = JSON.stringify(report());
  assert.equal((await send(padded + " ".repeat(256 * 1024 - Buffer.byteLength(padded)))).status, 201);
  assert.equal(calls.length, 1);
});

test("nothing in the report can leave the code block or become a mention, link or image", () => {
  const hostile = "``` \n````\n@octocat #12 graseeel/Versailles#3 ![x](https://x.test/a.png) <img src=x> </code></pre> ~~~";
  const lines = JSON.stringify(entry({ message: hostile }));
  const { title, body } = makeIssue(report({
    comment: `${hostile}${"`".repeat(300)}`,
    errors: [entry({ message: hostile, appVersion: "GH-12" })],
    environment: { ...report().environment, appVersion: "GH-12" },
    logAttachment: { ...report().logAttachment, text: lines },
  }));
  assert.equal(title, "Relato de falha (planner)");
  let fence = null;
  const outside = [];
  for (const line of body.split(/\r\n|\n|\r/)) {
    const run = line.match(/^ {0,3}(`{3,})(.*)$/);
    if (fence === null && run) fence = run[1].length;
    else if (fence !== null && run && run[1].length >= fence && run[2].trim() === "") fence = null;
    else if (fence === null) outside.push(line);
  }
  assert.equal(fence, null);
  assert.ok(body.includes(`\n${"`".repeat(301)}json\n`), "the fence is longer than any run inside");
  assert.deepEqual(outside.filter(Boolean), [
    "Relato enviado pelo app. O conteúdo é de quem enviou e não foi verificado.",
    "Registro de erros (1 de 1, os mais recentes):",
  ]);
  assert.doesNotMatch(body, /[@#][\p{L}\p{N}]/u);
});

test("personal data is masked again, also when disguised", () => {
  const secrets = {
    "maria.silva@example.com": "e-mail", "maria\u200b@exam\u200bple.com": "e-mail", "ｍaria＠example.com": "e-mail",
    "529.982.247-25": "CPF", "52998224725": "CPF", "4111 1111 1111 1111": "card", "4111-1111-1111-1111": "card",
    "/Users/maria/Documents/a.txt": "path", "file:///Users/maria/a": "path", "%2FUsers%2Fmaria%2Fa": "path", "_Users_maria_a": "path",
    "C:\\Users\\Maria Silva\\Documents\\a.txt": "windows path with space", "C:/Users/Maria Silva/a.txt": "windows slash path with space",
    "ghp_abcdefghijklmnopqrstuvwxyz0123456789": "key", "github_pat_11ABCDEFG0abcdefghijkl": "key", "sk-proj-abcdefghijkl": "key",
    "AKIAIOSFODNN7EXAMPLE": "key", "eyJhbGciOi.eyJzdWIiOi.c2lnbmF0dXJl": "key", "Bearer abc.def": "key",
    "senha: hunter2": "secret", 'token="hunter2"': "secret", "a senha é hunter2": "secret",
    "0123456789abcdef0123456789abcdef": "token", "-----BEGIN RSA PRIVATE KEY----- hunter2 -----END RSA PRIVATE KEY-----": "key",
  };
  for (const [secret, kind] of Object.entries(secrets)) {
    const text = JSON.stringify(entry({ message: `antes ${secret} depois` }));
    const { body } = makeIssue(report({ comment: `antes ${secret} depois`, errors: [entry({ message: secret })], logAttachment: { ...report().logAttachment, text } }));
    assert.ok(!body.includes(secret), `${kind}: ${secret}`);
    assert.doesNotMatch(body, /maria|silva|exam\S*ple\.com|529|4111|hunter2|abcdef|eyJ|AKIA/i, `${kind}: ${secret}`);
    assert.match(body, /antes/);
    assert.match(body, /depois/);
  }
});

test("ordinary diagnostics survive the masks", () => {
  const { body } = makeIssue(report({ errors: [entry({ code: "speech_recognizer_unavailable", message: "HTTP 503 after 12.5 s, NSURLErrorDomain -1009" })] }));
  for (const kept of ["speech_recognizer_unavailable", "HTTP 503 after 12.5 s, NSURLErrorDomain -1009", "Version_27.3.0__Build_26D60_", "2026-12-22T10:05:00Z", "Mac16,1"]) assert.ok(body.includes(kept), kept);
});

test("the largest accepted report fits in an issue and keeps the newest log lines", () => {
  const text = Array.from({ length: 700 }, (_, index) => JSON.stringify(entry({ code: `line.${index}`, message: "@`".repeat(20) }))).join("\n");
  const { body } = makeIssue(report({ comment: "`".repeat(8_000), errors: Array(20).fill(entry({ message: "@".repeat(2_000) })), logAttachment: { ...report().logAttachment, text } }));
  assert.ok(body.length < 65_536, String(body.length));
  const usual = makeIssue(report({ logAttachment: { ...report().logAttachment, text } })).body;
  assert.ok(usual.length < 65_536 && usual.includes("line.699") && !usual.includes('"line.0"'));
});

test("limits hold when reports arrive together", async (t) => {
  const { send, calls } = await start(t, { perPerson: 3, github: async () => { await new Promise(setImmediate); return Response.json({ number: 1 }, { status: 201 }); } });
  const statuses = (await Promise.all(Array.from({ length: 12 }, () => send()))).map((response) => response.status);
  assert.equal(statuses.filter((status) => status === 201).length, 3);
  assert.equal(statuses.filter((status) => status === 429).length, 9);
  assert.equal(calls.length, 3);
});

test("quota: per person, in total, per day, and closed when misconfigured", () => {
  let now = Date.UTC(2026, 11, 22, 23, 59);
  const take = createQuota({ perPerson: 2, perDay: 3, now: () => now });
  assert.deepEqual(["a", "a", "a", "b", "c"].map(take), [true, true, false, true, false]);
  now += 60_000;
  assert.equal(take("a"), true);
  const ipv6 = createQuota({ perPerson: 1, perDay: 9 });
  assert.deepEqual(["2001:db8:1:2::1", "2001:db8:1:2:3:4:5:6", "2001:db8:1:3::1"].map(ipv6), [true, false, true]);
  assert.equal(createQuota({ perPerson: NaN, perDay: 50 })("a"), false);
  assert.equal(createQuota({ perPerson: 5, perDay: NaN })("a"), false);
});

test("a refused report does not use up the quota", async (t) => {
  const { send } = await start(t, { perPerson: 1 });
  for (let i = 0; i < 3; i += 1) assert.equal((await send("{}")).status, 400);
  assert.equal((await send()).status, 201);
  assert.equal((await send()).status, 429);
});

test("only the configured header can name the sender", async (t) => {
  const forged = (index) => ({ headers: { "X-Forwarded-For": `203.0.113.${index}`, "X-Real-IP": `203.0.113.${index}`, "CF-Connecting-IP": `203.0.113.${index}` } });
  const closed = await start(t, { perPerson: 1 });
  assert.equal((await closed.send(report(), forged(1))).status, 201);
  assert.equal((await closed.send(report(), forged(2))).status, 429);

  const open = await start(t, { perPerson: 1, addressHeader: "CF-Connecting-IP" });
  assert.equal((await open.send(report(), forged(1))).status, 201);
  assert.equal((await open.send(report(), forged(2))).status, 201);
  assert.equal((await open.send(report(), forged(2))).status, 429);
  // Not a single address: falls back to the connection, shared by all of these.
  const statuses = [];
  for (const value of ["invented-1", "invented-2", "1.1.1.1, 2.2.2.2"]) statuses.push((await open.send(report(), { headers: { "CF-Connecting-IP": value } })).status);
  assert.deepEqual(statuses, [201, 429, 429]);
});

test("the address check only exists while it is switched on", async (t) => {
  const on = await start(t, { checkAddress: true, addressHeader: "cf-connecting-ip" });
  const response = await fetch(on.url, { headers: { "CF-Connecting-IP": "203.0.113.9" } });
  assert.deepEqual(await response.json(), { address: "203.0.113.9" });
  assert.deepEqual(await (await fetch(on.url)).json(), { address: "127.0.0.1" });
});

test("GitHub failures give a generic answer and leak nothing", async (t) => {
  const failures = {
    "status 401": () => Response.json({ message: `Bad credentials ${TOKEN}` }, { status: 401 }),
    "status 307": () => new Response(null, { status: 307, headers: { Location: "https://elsewhere.test" } }),
    "status 201": () => Response.json({ number: "62" }, { status: 201 }),
    SyntaxError: () => new Response("<html>", { status: 201 }),
    TypeError: () => { throw new TypeError(`fetch failed ${TOKEN}`); },
    TimeoutError: ({ signal }) => new Promise((_, reject) => signal.addEventListener("abort", () => reject(signal.reason))),
  };
  for (const [reason, github] of Object.entries(failures)) {
    const { send, logs } = await start(t, { github, timeout: 50 });
    const response = await send(report({ comment: "conteúdo reservado" }));
    assert.equal(response.status, 502, reason);
    assert.deepEqual(await response.json(), { error: "Não foi possível registrar o relato agora." });
    assert.deepEqual(logs, [`relay: ${reason}`]);
  }
});

test("without a key nothing is sent and no quota is used", async (t) => {
  const { send, calls, logs } = await start(t, { token: "", takeQuota: () => assert.fail("quota used") });
  assert.equal((await send()).status, 502);
  assert.equal(calls.length, 0);
  assert.deepEqual(logs, ["relay: GITHUB_TOKEN is missing"]);
});

test("a sender that gives up midway does not disturb the next one", async (t) => {
  const { url, send, logs } = await start(t);
  const broken = httpRequest(url, { method: "POST", headers: { "Content-Type": "application/json", "Content-Length": 1_000 } });
  broken.on("error", () => {});
  await new Promise((resolve) => broken.write("{", resolve));
  broken.destroy();
  assert.equal((await send()).status, 201);
  assert.deepEqual(logs, []);
});

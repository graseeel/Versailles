// Receives the "Report a problem" package from the app and opens one public GitHub issue.
// Request bodies, sender addresses and the GitHub key are never logged or written to disk.
import { createHmac, randomBytes } from "node:crypto";
import { createServer } from "node:http";
import { isIP } from "node:net";

const REPOSITORY = "graseeel/Versailles";
const MAX_BODY_BYTES = 256 * 1024;
// GitHub refuses issue bodies over 65,536 characters; the rest is room for the fences.
const MAX_REPORT_CHARACTERS = 55_000;
const MESSAGES = {
  400: "Relato inválido.",
  405: "Use POST.",
  413: "Relato grande demais.",
  415: "Envie JSON.",
  429: "Limite de relatos atingido. Tente amanhã.",
  502: "Não foi possível registrar o relato agora.",
};

class Refusal extends Error {
  constructor(status) {
    super(MESSAGES[status]);
    this.status = status;
  }
}

// --- Exact shape of FailureReportPackage, schema version 1 ---

const AREAS = ["voice", "planner", "action", "permission", "observation", "provider", "configuration", "reporting", "other"];
const is = (expected) => (value) => value === expected;
const text = (limit) => (value) => typeof value === "string" && value.length <= limit;
const matches = (pattern) => (value) => typeof value === "string" && pattern.test(value);
const label = (limit) => matches(new RegExp(`^[\\p{L}\\p{M}\\p{N}._-]{0,${limit}}$`, "u"));
const date = matches(/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$/);
const shape = (required, optional = {}) => (value) =>
  value !== null && typeof value === "object" && !Array.isArray(value) &&
  Object.keys(required).every((key) => Object.hasOwn(value, key)) &&
  Object.entries(value).every(([key, field]) =>
    Object.hasOwn(required, key) ? required[key](field) : Object.hasOwn(optional, key) && optional[key](field));

const parseLog = (log) => log.split("\n").filter(Boolean).map((line) => JSON.parse(line));
const level = (value) => typeof value === "number" && value >= 0 && value <= 1;
const count = (limit) => (value) => Number.isInteger(value) && value >= 0 && value <= limit;
const oneOf = (...values) => (value) => values.includes(value);
// The app counts visible characters, which can take several units here: hence the wider limits.
const isEntry = shape({ occurredAt: date, appVersion: label(40), area: (value) => AREAS.includes(value), code: label(80), message: text(2_000) });
const isReport = shape({
  schemaVersion: is(1),
  createdAt: date,
  environment: shape(
    { appVersion: label(40), systemName: label(40), systemVersion: label(80), localeIdentifier: label(40) },
    { macModel: matches(/^[A-Za-z]{3,12}\d{1,2},\d{1,4}$/) },
  ),
  errors: (value) => Array.isArray(value) && value.length <= 20 && value.every(isEntry),
}, {
  comment: text(8_000),
  voice: shape({ recognizerFailures: count(9_999) }, {
    appleModel: oneOf("reserved", "ready", "missing", "unsupported"),
    noise: level, minimum: level, loudestVoice: level,
    microphone: oneOf("builtIn", "bluetooth", "usb", "other"), sampleRate: count(1_000_000), channels: count(999),
  }),
  logAttachment: shape({
    filename: is("versailles-errors.log"),
    mediaType: is("application/x-ndjson"),
    text: (value) => typeof value === "string" && parseLog(value).every(isEntry),
  }),
});

// --- Second privacy pass, independent from the one in the app ---

const MASKS = [
  [/-----BEGIN [A-Z ]{0,40}PRIVATE KEY-----.*?(?:-----END [A-Z ]{0,40}PRIVATE KEY-----|$)/gs, "<chave>"],
  [/[\p{L}\p{N}._%+'-]{1,64}@[\p{L}\p{N}.-]{1,255}/gu, "<e-mail>"],
  [/[A-Za-z]:(?:[/\\]|%2F)Users(?:[/\\]|%2F)[^/\\"'<>|\r\n]{1,64}?(?:[/\\]|%2F)[^\s"']*/gi, "/Users/<pessoa>"],
  [/(?:(?:[/\\]|%2F)(?:Users|home)(?:[/\\]|%2F)|_Users_)[^\s"']*/gi, "/Users/<pessoa>"],
  [/\bBearer\s+[^\s"',;]+/gi, "Bearer <chave>"],
  [/((?:senha|password|passwd|chave|segredo|secret|token|api[ _-]?key)["']?(?:\s{0,3}[:=]\s{0,3}|\s{1,3}(?:é|is)\s{1,3}))("[^"]*"|'[^']*'|[^\s,;]+)/gi, "$1<chave>"],
  [/(?<![A-Za-z0-9])(?:gh[a-z]_|github_pat_|[sp]k[-_]|xox[a-z]-|AKIA|AIza|eyJ)[\w.-]{8,}/g, "<chave>"],
  [/(?<![\w-])(?=[\w-]*\d)(?=[\w-]*[A-Za-z])[\w-]{24,}={0,2}/g, "<chave>"],
  [/\d(?:[ .()/_-]{0,2}\d){9,}/g, "<número>"], // CPF, card and phone numbers
];

// Invisible characters go first: they could hide an address from the patterns above.
// The zero-width space keeps "@name" and "#12" inert even outside the code block.
function clean(value) {
  const plain = value.normalize("NFKC").replace(/\p{Cf}/gu, "").replace(/[\p{Cc}\u2028\u2029]/gu, " ");
  return MASKS.reduce((result, [pattern, mask]) => result.replace(pattern, mask), plain).replace(/[@#]/g, "$&\u200b");
}
const masked = (key, value) => (typeof value === "string" && !date(value) ? clean(value) : value);

// --- The issue ---

function codeBlock(content) {
  // Longer than any run of backticks inside, so the content cannot close it.
  const longest = (content.match(/`+/g) ?? []).reduce((length, run) => Math.max(length, run.length), 2);
  const fence = "`".repeat(longest + 1);
  return `${fence}json\n${content}\n${fence}`;
}

export function makeIssue({ logAttachment, ...report }) {
  const summary = JSON.stringify(report, masked, 2).slice(0, MAX_REPORT_CHARACTERS);
  const entries = parseLog(logAttachment?.text ?? "");
  const kept = [];
  let room = MAX_REPORT_CHARACTERS - summary.length;
  for (const entry of entries.toReversed()) {
    const line = JSON.stringify(entry, masked);
    room -= line.length + 1;
    if (room < 0) break;
    kept.unshift(line);
  }
  const version = report.environment.appVersion;
  const title = ["Relato de falha", /^\d{1,4}(\.\d{1,4}){1,3}$/.test(version) && `no app ${version}`, report.errors.at(-1)?.area && `(${report.errors.at(-1).area})`];
  const body = ["Relato enviado pelo app. O conteúdo é de quem enviou e não foi verificado.", codeBlock(summary)];
  if (kept.length > 0) body.push(`Registro de erros (${kept.length} de ${entries.length}, os mais recentes):`, codeBlock(kept.join("\n")));
  return { title: title.filter(Boolean).join(" "), body: body.join("\n\n") };
}

async function openIssue(issue, { token, fetch, timeout }) {
  const response = await fetch(`https://api.github.com/repos/${REPOSITORY}/issues`, {
    method: "POST",
    headers: {
      Accept: "application/vnd.github+json",
      Authorization: `Bearer ${token}`,
      "Content-Type": "application/json",
      "User-Agent": "versailles-relay",
      "X-GitHub-Api-Version": "2026-03-10",
    },
    body: JSON.stringify(issue),
    redirect: "manual",
    signal: AbortSignal.timeout(timeout),
  });
  const number = response.status === 201 ? (await response.json()).number : undefined;
  if (!Number.isSafeInteger(number)) throw new Error(`status ${response.status}`);
  return { reference: `issue-${number}`, issueURL: `https://github.com/${REPOSITORY}/issues/${number}` };
}

// --- Limits, in memory: correct for a single instance only ---

export function createQuota({ perPerson, perDay, now = Date.now }) {
  let today, salt, total, people;
  // Synchronous on purpose: two reports arriving together cannot read the same count.
  return (address) => {
    const day = Math.floor(now() / 86_400_000);
    if (day !== today) [today, salt, total, people] = [day, randomBytes(32), 0, new Map()];
    // One IPv6 connection owns a whole /64, so only that part counts.
    const network = isIP(address) === 6 ? address.split("::")[0].split(":").slice(0, 4).join(":") : address;
    const person = createHmac("sha256", salt).update(network).digest("base64");
    const sent = people.get(person) ?? 0;
    if (!(total < perDay && sent < perPerson)) return false; // a limit that is not a number closes the door
    total += 1;
    people.set(person, sent + 1);
    return true;
  };
}

// --- HTTP ---

async function readBody(request) {
  const chunks = [];
  let size = 0;
  for await (const chunk of request.iterator({ destroyOnReturn: false })) {
    size += chunk.length;
    if (size > MAX_BODY_BYTES) throw new Refusal(413);
    chunks.push(chunk);
  }
  return Buffer.concat(chunks);
}

function parseReport(bytes) {
  try {
    const report = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(bytes));
    if (isReport(report)) return report;
  } catch {}
  throw new Refusal(400);
}

export function createRelay({ token, takeQuota, addressHeader = "", checkAddress = false, fetch = globalThis.fetch, timeout = 8_000, log = console.error }) {
  // Without a header the platform vouches for, only the connection itself is trusted.
  const addressOf = (request) => {
    const claimed = request.headers[addressHeader.toLowerCase()] ?? "";
    return isIP(claimed) ? claimed : (request.socket.remoteAddress ?? "").replace(/^::ffff:(?=\d+\.)/, "");
  };
  const handle = async (request) => {
    if (checkAddress && request.method === "GET") return [200, { address: addressOf(request) }];
    if (request.method !== "POST") throw new Refusal(405);
    if (!/^application\/json\s*(;|$)/i.test(request.headers["content-type"] ?? "")) throw new Refusal(415);
    const issue = makeIssue(parseReport(await readBody(request)));
    if (!token) throw new Error("GITHUB_TOKEN is missing");
    if (!takeQuota(addressOf(request))) throw new Refusal(429);
    return [201, await openIssue(issue, { token, fetch, timeout })];
  };
  const server = createServer(async (request, response) => {
    const [status, answer] = await handle(request).catch((error) => {
      if (error instanceof Refusal) return [error.status, { error: error.message }];
      // Never the error itself: it could quote the request.
      if (!request.errored) log(`relay: ${/^status \d+$|^GITHUB_TOKEN is missing$/.test(error.message) ? error.message : error.name}`);
      return [502, { error: MESSAGES[502] }];
    });
    response.writeHead(status, { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store", ...(status === 405 && { Allow: "POST" }) });
    response.end(JSON.stringify(answer));
  });
  server.requestTimeout = 15_000;
  return server;
}

if (import.meta.main) {
  const { PORT = "3000", GITHUB_TOKEN = "", MAX_PER_PERSON = "5", MAX_PER_DAY = "50", ADDRESS_HEADER, CHECK_ADDRESS } = process.env;
  const server = createRelay({
    token: GITHUB_TOKEN.trim(),
    takeQuota: createQuota({ perPerson: Number(MAX_PER_PERSON), perDay: Number(MAX_PER_DAY) }),
    addressHeader: ADDRESS_HEADER,
    checkAddress: CHECK_ADDRESS === "1",
  });
  server.listen(Number(PORT));
  process.once("SIGTERM", () => server.close());
}

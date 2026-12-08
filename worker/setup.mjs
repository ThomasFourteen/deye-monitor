#!/usr/bin/env node
// Interactive setup of the Cloudflare worker for this fork: `node setup.mjs`, from the worker/ folder,
// after `npx wrangler login` and the first `npx wrangler deploy`.
//
// It asks for the values, checks each one against the real service (Telegram, Deye Cloud, GitHub,
// YASNO) before storing anything, generates the random secrets, stores everything as worker secrets
// and points the Telegram bot at the worker. Nothing is written to disk and nothing is sent anywhere
// except to those services and to your own Cloudflare account (through wrangler).
import { spawnSync } from "node:child_process";
import { createHash, randomBytes } from "node:crypto";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";

const DEYE_URL = "https://eu1-developer.deyecloud.com";
const YASNO_URL = "https://app.yasno.ua/api/blackout-service/public/shutdowns/regions/25/dsos/902/planned-outages";
const HOST_RE = /^[a-z0-9-]+(\.[a-z0-9-]+)*\.workers\.dev$/;
const TRIES = 3;

export const sha256hex = (text) => createHash("sha256").update(text, "utf8").digest("hex");

/** "https://Name.sub.workers.dev/app" → "name.sub.workers.dev", or null when it is not a workers.dev host.
 *  A bare account subdomain ("sub.workers.dev") gets the worker's name in front: that is the worker's address. */
export function workerHost(input, workerName = "") {
  const host = String(input || "").trim().toLowerCase().replace(/^https?:\/\//, "").split(/[/?#]/)[0];
  if (!HOST_RE.test(host)) return null;
  return workerName && host.split(".").length === 3 ? `${workerName}.${host}` : host;
}

export function nameFromConfig(toml) {
  const m = /^\s*name\s*=\s*"([^"]+)"/m.exec(toml || "");
  return m ? m[1] : null;
}

/** The worker answers its own greeting at this host (a new workers.dev name can need a minute to appear). */
async function workerAnswers(io, host) {
  for (let i = 0; i < 6; i++) {
    try {
      const resp = await io.fetch(`https://${host}/`);
      if (resp.status === 200 && (await resp.text()).includes("deye-monitor bot")) return true;
    } catch { /* not resolvable yet */ }
    if (i < 5) await (io.sleep || ((ms) => new Promise((r) => setTimeout(r, ms))))(5000);
  }
  return false;
}

export function repoFromConfig(toml) {
  const m = /^\s*GITHUB_REPO\s*=\s*"([^"]+)"/m.exec(toml || "");
  return m ? m[1] : null;
}

async function json(fetchFn, url, init) {
  try {
    const resp = await fetchFn(url, init);
    let body = null;
    try { body = await resp.json(); } catch { /* not JSON */ }
    return { status: resp.status, body };
  } catch (e) {  // the message may contain the URL, and Telegram URLs contain the token
    return { status: 0, body: null, error: e && e.name ? e.name : "network error" };
  }
}

const post = (fetchFn, url, body, headers = {}) => json(fetchFn, url, {
  method: "POST", headers: { "Content-Type": "application/json", ...headers }, body: JSON.stringify(body) });

/** Ask until `check` accepts the answer; `check` returns a value (kept) or throws an Error to explain. */
async function until(io, question, opts, check) {
  for (let i = 0; i < TRIES; i++) {
    const answer = await io.ask(question, opts);
    try {
      return await check(answer);
    } catch (e) {
      io.log(`  ✗ ${e.message}`);
    }
  }
  throw new Error("Три невдалі спроби — зупиняюсь. Нічого не збережено, можна запустити ще раз.");
}

export async function setup(io) {
  const { log, fetch: f } = io;
  const tg = (token, method, body) => post(f, `https://api.telegram.org/bot${token}/${method}`, body);

  log("Налаштування воркера Cloudflare для deye-monitor.");
  log("Кожне значення перевіряється одразу. Секрети зберігаються лише у вашому акаунті Cloudflare.\n");

  // ---- 0. the worker must already be deployed: checked before anything is typed in
  if (io.workerMissing) {
    log("Перевіряю, що воркер уже опубліковано у вашому акаунті Cloudflare…");
    const why = await io.workerMissing();
    if (why) {
      throw new Error("Воркер deye-monitor-bot ще не опубліковано (або wrangler не увійшов в акаунт), тому секрети нікуди зберігати.\n" +
        "Виконайте в цій папці:  npx wrangler login   (якщо ще не входили), потім  npx wrangler deploy\n" +
        "і дочекайтесь рядка з адресою https://deye-monitor-bot.….workers.dev. Потім знову: node setup.mjs\n" +
        `(відповідь wrangler: ${why})`);
    }
    log("  ✓ воркер знайдено\n");
  }

  // ---- 1. worker
  const finish = io.mode === "finish";  // only the address, the webhook and the GitHub hand-over again
  const steps = finish ? 2 : 6;
  const workerName = io.workerName || "deye-monitor-bot";
  const host = await until(io, `1/${steps} · Адреса воркера (рядок https://${workerName}.….workers.dev з виводу wrangler deploy): `, {}, async (a) => {
    const h = workerHost(a, workerName);
    if (!h) throw new Error(`Це не схоже на адресу виду ${workerName}.піддомен.workers.dev`);
    log(`  перевіряю https://${h} (до пів хвилини)…`);
    if (!(await workerAnswers(io, h))) {
      throw new Error(`За адресою https://${h} воркер не відповідає. Скопіюйте рядок точно як у виводі wrangler deploy: ` +
        `https://${workerName}.ВАШ-ПІДДОМЕН.workers.dev`);
    }
    return h;
  });
  log(`  ✓ воркер відповідає: https://${host}`);

  // ---- 2. Telegram
  const token = await until(io, `2/${steps} · Токен бота від @BotFather: `, { hidden: true }, async (a) => {
    if (!/^\d+:[\w-]{20,}$/.test(a)) throw new Error("Токен має вигляд 1234567890:AA… — скопіюйте його ще раз");
    const r = await tg(a, "getMe", {});
    if (!r.body || !r.body.ok) throw new Error(`Telegram не прийняв токен: ${(r.body && r.body.description) || r.error || r.status}`);
    return a;
  });
  log("  ✓ Telegram прийняв токен");
  const chat = await until(io, "    Ваш chat id (число, яке бот надіслав у «Ваш chat id: …»): ", {}, async (a) => {
    if (!/^-?\d+$/.test(a)) throw new Error("Потрібні лише цифри");
    const r = await tg(token, "sendMessage", { chat_id: Number(a), text: "⚙️ Налаштовую воркер Cloudflare…" });
    if (!r.body || !r.body.ok) throw new Error(`Бот не може написати в цей чат: ${(r.body && r.body.description) || r.error || r.status}`);
    return a;
  });
  log("  ✓ тестове повідомлення доставлено");
  if (finish) return store(io, tg, { host, token, chat, repo: io.repo || "ThomasFourteen/deye-monitor", extra: [] });

  // ---- 3. Deye Cloud
  let deye = null;
  for (let i = 0; i < TRIES && !deye; i++) {
    const appId = await io.ask("3/6 · Deye AppId (developer.deyecloud.com): ", {});
    const appSecret = await io.ask("    Deye AppSecret: ", { hidden: true });
    const email = await io.ask("    Email від Deye Cloud: ", {});
    const pwHash = sha256hex(await io.ask("    Пароль від Deye Cloud: ", { hidden: true }));
    const r = await post(f, `${DEYE_URL}/v1.0/account/token?appId=${encodeURIComponent(appId)}`,
                         { appSecret, email, password: pwHash });
    if (r.body && r.body.success && r.body.accessToken) {
      deye = { appId, appSecret, email, pwHash, access: String(r.body.accessToken).replace(/^bearer\s+/i, "") };
    } else {
      log(`  ✗ Deye не пустив: ${(r.body && (r.body.msg || r.body.code)) || r.error || r.status}. Спробуйте ще раз.`);
    }
  }
  if (!deye) throw new Error("Вхід у Deye Cloud не вдався тричі — зупиняюсь. Нічого не збережено.");
  log("  ✓ вхід у Deye Cloud працює");
  const auth = { Authorization: `Bearer ${deye.access}` };
  const stations = ((await post(f, `${DEYE_URL}/v1.0/station/list`, { page: 1, size: 20 }, auth)).body || {}).stationList || [];
  const inverters = [];
  for (const s of stations.slice(0, 5)) {
    const devs = ((await post(f, `${DEYE_URL}/v1.0/station/device`, { stationIds: [s.id] }, auth)).body || {}).deviceListItems || [];
    for (const d of devs) if (String(d.deviceType || "").toUpperCase() === "INVERTER") inverters.push(String(d.deviceSn));
  }
  let sn;
  if (inverters.length === 1) {
    sn = inverters[0];
    log(`  ✓ знайдено інвертор ${sn}`);
  } else if (inverters.length > 1) {
    inverters.forEach((x, i) => log(`    ${i + 1}) ${x}`));
    sn = await until(io, "    Кілька інверторів — введіть номер потрібного: ", {}, async (a) => {
      const pick = inverters[Number(a) - 1];
      if (!pick) throw new Error("Введіть номер зі списку");
      return pick;
    });
  } else {
    sn = await until(io, "    Інвертор не знайдено автоматично — введіть його серійний номер: ", {}, async (a) => {
      if (!/^\w{6,}$/.test(a)) throw new Error("Серійний номер — літери й цифри без пробілів");
      return a;
    });
  }

  // ---- 4. GitHub
  const repo = io.repo || "ThomasFourteen/deye-monitor";
  const gh = { Accept: "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28", "User-Agent": "deye-monitor-setup" };
  const ghToken = await until(io, `4/6 · Токен GitHub (fine-grained, лише ${repo}, Actions: Read and write): `, { hidden: true }, async (a) => {
    if (a.length < 20) throw new Error("Це не схоже на токен GitHub");
    const headers = { ...gh, Authorization: `Bearer ${a}` };
    const base = `https://api.github.com/repos/${repo}/actions/workflows/monitor.yml`;
    const read = await json(f, base, { headers });
    if (read.status !== 200) throw new Error(`GitHub не дав прочитати сценарій (HTTP ${read.status || read.error}): перевірте, що токен виданий на ${repo} з правом Actions`);
    const run = await json(f, `${base}/dispatches`, { method: "POST", headers, body: JSON.stringify({ ref: "main" }) });
    if (run.status !== 204) throw new Error(`GitHub не дав запустити сценарій (HTTP ${run.status || run.error}): потрібне право Actions: Read and write`);
    return a;
  });
  log("  ✓ GitHub прийняв токен (запущено один перевірочний запуск Deye monitor)");

  // ---- 5. YASNO
  let groups = null;
  const y = await json(f, YASNO_URL);
  if (y.status === 200 && y.body && typeof y.body === "object") groups = Object.keys(y.body);
  const group = await until(io, "5/6 · Група YASNO, напр. 53.1 (Enter — без графіка): ", {}, async (a) => {
    const g = a.replace(",", ".");
    if (!g) return "";
    if (!/^\d{1,3}\.\d$/.test(g)) throw new Error("Група має вигляд 53.1");
    if (groups && !groups.includes(g)) {
      throw new Error(`Групи ${g} немає у відповіді YASNO для Києва. Є такі: ${groups.slice(0, 40).join(", ")}${groups.length > 40 ? ", …" : ""}`);
    }
    return g;
  });
  if (!group) log("  – без графіка YASNO");
  else log(groups ? `  ✓ група ${group} є в графіку YASNO` : `  ! не вдалося перевірити групу (YASNO не відповів) — зберігаю ${group} як є`);

  return store(io, tg, { host, token, chat, repo, extra: [
    ["DEYE_CLOUD_APP_ID", deye.appId], ["DEYE_CLOUD_APP_SECRET", deye.appSecret], ["DEYE_CLOUD_EMAIL", deye.email],
    ["DEYE_CLOUD_PASSWORD_SHA256", deye.pwHash], ["DEYE_CLOUD_DEVICE_SN", sn], ["GITHUB_TOKEN", ghToken],
    ["GUEST_KEY", randomBytes(32).toString("hex")], ...(group ? [["YASNO_GROUP", group]] : []),
  ] });
}

/** Store the secrets, point the bot at the worker and print what still has to go into GitHub. */
async function store(io, tg, { host, token, chat, repo, extra }) {
  const { log } = io;
  const cacheSecret = randomBytes(32).toString("hex");
  const webhookSecret = randomBytes(32).toString("hex");
  const secrets = [
    ["WORKER_HOST", host], ["TELEGRAM_BOT_TOKEN", token], ["TELEGRAM_CHAT_ID", chat],
    ["TELEGRAM_WEBHOOK_SECRET", webhookSecret], ["CACHE_SECRET", cacheSecret], ...extra,
  ];
  log(`\nЗберігаю ${secrets.length} секретів у Cloudflare (кожен кілька секунд)…`);
  for (const [i, [name, value]] of secrets.entries()) {
    const err = await io.putSecret(name, value);
    if (err) throw new Error(`Не вдалося зберегти ${name}: ${err}\nПеревірте, що ви в папці worker/ і виконали npx wrangler login та npx wrangler deploy.`);
    log(`  ✓ ${i + 1}/${secrets.length} ${name}`);
  }

  const hook = await tg(token, "setWebhook", { url: `https://${host}/telegram`, secret_token: webhookSecret,
    allowed_updates: ["message", "callback_query"], drop_pending_updates: true });
  if (!hook.body || !hook.body.ok) throw new Error(`Telegram не прийняв адресу воркера: ${(hook.body && hook.body.description) || hook.error || hook.status}`);
  log("  ✓ бот тепер надсилає команди воркеру");
  await tg(token, "setChatMenuButton", { chat_id: Number(chat),
    menu_button: { type: "web_app", text: "Дашборд", web_app: { url: `https://${host}/app` } } });
  await tg(token, "sendMessage", { chat_id: Number(chat),
    text: "✅ Воркер налаштовано. Напишіть /status — відповідь має прийти за кілька секунд." });

  log(`
ГОТОВО. Залишилось два кроки в GitHub (сторінка відкривається в браузері):

A) Секрет — https://github.com/${repo}/settings/secrets/actions/new
     Name:   CACHE_SECRET
     Secret: ${cacheSecret}

B) Змінні — https://github.com/${repo}/settings/variables/actions/new  (три рази)
     WORKER_URL     = https://${host}
     LIVE_ALERTS    = worker
     TELEGRAM_POLL  = 0

Поки крок B не зроблено, про світло писатимуть і воркер, і GitHub (дублі).
Якщо запустите цей скрипт ще раз, CACHE_SECRET буде новий — оновіть його і в GitHub.`);
  return { host, repo, secrets: secrets.map(([name]) => name) };
}

// ---------------------------------------------------------------- real terminal and wrangler
/** One line from the terminal; with hidden=true nothing is echoed (pasting works). */
function terminalAsk() {
  let piped = null;  // not a terminal (tests, pipes): read whole lines
  return (question, { hidden = false } = {}) => new Promise((resolve, reject) => {
    const { stdin, stdout } = process;
    stdout.write(question);
    if (!stdin.isTTY) {
      if (!piped) piped = readFileSync(0, "utf8").split("\n");
      return piped.length ? resolve(piped.shift().trim()) : reject(new Error("Немає більше вводу"));
    }
    let buf = "";
    const done = () => {
      stdin.setRawMode(false); stdin.pause(); stdin.off("data", onData);
      stdout.write(hidden && buf ? `(приховано, ${buf.trim().length} символів)\n` : "\n");
      resolve(buf.trim());
    };
    const onData = (chunk) => {
      for (const c of chunk) {
        if (c === "\r" || c === "\n" || c === "\u0004") return done();
        if (c === "\u0003") { stdin.setRawMode(false); stdout.write("\n"); process.exit(130); }
        if (c === "\u007f" || c === "\b") {
          if (buf && !hidden) stdout.write("\b \b");
          buf = buf.slice(0, -1);
        } else if (c >= " ") {
          buf += c;
          if (!hidden) stdout.write(c);
        }
      }
    };
    stdin.setEncoding("utf8"); stdin.setRawMode(true); stdin.resume(); stdin.on("data", onData);
  });
}

/** Run wrangler without a terminal; "" = ok, otherwise the last lines it printed. */
function wrangler(args, input = "") {
  const r = spawnSync("npx", ["--yes", "wrangler", ...args], { input, encoding: "utf8", shell: process.platform === "win32" });
  if (r.status === 0) return "";
  const out = `${r.stdout || ""}${r.stderr || ""}`.replace(/\x1b\[[0-9;]*m/g, "").trim().split("\n").map((l) => l.trim()).filter(Boolean);
  return out.slice(-6).join(" | ") || (r.error && r.error.message) || `код ${r.status}`;
}

/** Store one worker secret through wrangler (value on stdin, never on the command line). "" = ok. */
const wranglerPutSecret = (name, value) => wrangler(["secret", "put", name], value);

/** "" when the worker from wrangler.toml exists in the logged-in account (listing its secrets works). */
const wranglerWorkerMissing = () => wrangler(["secret", "list"]);

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  let repo = null, workerName = null;
  try {
    const toml = readFileSync(new URL("./wrangler.toml", import.meta.url), "utf8");
    repo = repoFromConfig(toml); workerName = nameFromConfig(toml);
  } catch { /* defaults */ }
  // `node setup.mjs --finish`: the Deye and GitHub secrets are already stored; redo only the worker
  // address, the Telegram webhook and the values for GitHub.
  setup({ ask: terminalAsk(), fetch: globalThis.fetch, putSecret: async (n, v) => wranglerPutSecret(n, v),
          workerMissing: async () => wranglerWorkerMissing(), log: (line) => console.log(line), repo, workerName,
          mode: process.argv.includes("--finish") ? "finish" : "full" })
    .catch((e) => { console.error(`\n✗ ${e.message}`); process.exit(1); });
}

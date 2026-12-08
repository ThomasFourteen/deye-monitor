// node test/setup.test.mjs — the setup script against fake Telegram / Deye / GitHub / YASNO / wrangler.
import assert from "node:assert/strict";
import { nameFromConfig, repoFromConfig, setup, sha256hex, workerHost } from "../setup.mjs";

assert.equal(workerHost("https://Deye-Monitor-Bot.Val.workers.dev/app?x=1"), "deye-monitor-bot.val.workers.dev");
assert.equal(workerHost("deye-monitor-bot.val.workers.dev"), "deye-monitor-bot.val.workers.dev");
assert.equal(workerHost("https://example.com"), null);
assert.equal(workerHost(""), null);
assert.equal(repoFromConfig('[vars]\nGITHUB_REPO = "o/r"\n'), "o/r");
assert.equal(nameFromConfig('name = "deye-monitor-bot"\nmain = "src/index.js"\n'), "deye-monitor-bot");
// the account subdomain alone is completed to the worker's address; a full address is left alone
assert.equal(workerHost("https://val.workers.dev", "deye-monitor-bot"), "deye-monitor-bot.val.workers.dev");
assert.equal(workerHost("https://deye-monitor-bot.val.workers.dev", "deye-monitor-bot"), "deye-monitor-bot.val.workers.dev");
assert.equal(workerHost("workers.dev", "deye-monitor-bot"), null);
assert.equal(sha256hex("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");

const TOKEN = "1234567890:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", GH = "github_pat_0123456789abcdef0123";
function world(over = {}) {
  const calls = [], put = [], lines = [];
  const cfg = { tokenOk: true, chatOk: true, deyeOk: true, ghRead: 200, ghRun: 204, groups: { "53.1": {}, "1.1": {} },
                inverters: ["2501111111"], putFails: null, ...over };
  const res = (body, status = 200) => ({ status, json: async () => { if (body === undefined) throw new Error("no body"); return body; },
                                         text: async () => (typeof body === "string" ? body : JSON.stringify(body ?? "")) });
  const fetch = async (url, init = {}) => {
    url = String(url);
    const body = init.body ? JSON.parse(init.body) : null;
    calls.push({ url, body, headers: init.headers || {} });
    if (url.endsWith(".workers.dev/")) {
      if (url !== "https://deye-monitor-bot.val.workers.dev/") throw new TypeError("fetch failed");  // no such host
      return res("deye-monitor bot\n");
    }
    if (url.includes("api.telegram.org")) {
      if (!url.includes(`bot${TOKEN}/`)) return res({ ok: false, description: "Unauthorized" }, 401);
      if (url.endsWith("/getMe")) return res(cfg.tokenOk ? { ok: true, result: {} } : { ok: false, description: "Unauthorized" });
      if (url.endsWith("/sendMessage")) return res(cfg.chatOk || body.chat_id === 42 ? { ok: true } : { ok: false, description: "Bad Request: chat not found" });
      return res({ ok: true });
    }
    if (url.includes("/account/token")) {
      return res(cfg.deyeOk && body.password === sha256hex("pw") ? { success: true, accessToken: "Bearer acc" } : { success: false, msg: "auth invalid" });
    }
    if (url.includes("/station/list")) return res({ success: true, stationList: [{ id: 7 }] });
    if (url.includes("/station/device")) {
      return res({ success: true, deviceListItems: [{ deviceSn: "L1", deviceType: "COLLECTOR" },
        ...cfg.inverters.map((deviceSn) => ({ deviceSn, deviceType: "INVERTER" }))] });
    }
    if (url.includes("api.github.com") && url.endsWith("/dispatches")) return res(undefined, cfg.ghRun);
    if (url.includes("api.github.com")) return res({}, cfg.ghRead);
    if (url.includes("app.yasno.ua")) return cfg.groups ? res(cfg.groups) : res(undefined, 503);
    throw new Error("unexpected " + url);
  };
  const io = (answers) => ({ fetch, log: (l) => lines.push(l), repo: "o/r", sleep: async () => {},
    ask: async () => { if (!answers.length) throw new Error("ran out of answers"); return answers.shift(); },
    putSecret: async (name, value) => { put.push([name, value]); return cfg.putFails === name ? "wrangler: not logged in" : ""; } });
  return { io, calls, put, lines };
}
const happy = ["https://deye-monitor-bot.val.workers.dev", TOKEN, "42", "app1", "sec1", "me@example.com", "pw", GH, "53,1"];

// ---- the whole flow
{
  const w = world();
  const out = await setup(w.io([...happy]));
  const stored = Object.fromEntries(w.put);
  assert.deepEqual(Object.keys(stored).sort(), ["CACHE_SECRET", "DEYE_CLOUD_APP_ID", "DEYE_CLOUD_APP_SECRET", "DEYE_CLOUD_DEVICE_SN",
    "DEYE_CLOUD_EMAIL", "DEYE_CLOUD_PASSWORD_SHA256", "GITHUB_TOKEN", "GUEST_KEY", "TELEGRAM_BOT_TOKEN", "TELEGRAM_CHAT_ID",
    "TELEGRAM_WEBHOOK_SECRET", "WORKER_HOST", "YASNO_GROUP"]);
  assert.equal(stored.WORKER_HOST, "deye-monitor-bot.val.workers.dev");
  assert.equal(stored.DEYE_CLOUD_PASSWORD_SHA256, sha256hex("pw"));   // the hash, never the password
  assert.ok(!w.put.some(([, v]) => v === "pw"));
  assert.equal(stored.DEYE_CLOUD_DEVICE_SN, "2501111111");            // found by itself, collectors skipped
  assert.equal(stored.YASNO_GROUP, "53.1");                           // "53,1" normalised
  assert.match(stored.CACHE_SECRET, /^[0-9a-f]{64}$/);
  assert.notEqual(stored.CACHE_SECRET, stored.TELEGRAM_WEBHOOK_SECRET);
  const hook = w.calls.find((c) => c.url.endsWith("/setWebhook"));
  assert.equal(hook.body.url, "https://deye-monitor-bot.val.workers.dev/telegram");
  assert.equal(hook.body.secret_token, stored.TELEGRAM_WEBHOOK_SECRET);
  assert.deepEqual(hook.body.allowed_updates, ["message", "callback_query"]);
  // the webhook is set only after every secret is stored
  assert.ok(w.calls.indexOf(hook) > w.calls.findIndex((c) => c.url.includes("app.yasno.ua")));
  const dispatch = w.calls.find((c) => c.url.endsWith("/dispatches"));
  assert.equal(dispatch.url, "https://api.github.com/repos/o/r/actions/workflows/monitor.yml/dispatches");
  assert.equal(dispatch.headers.Authorization, `Bearer ${GH}`);
  // Deye requests after the login carry the access token without the "Bearer " prefix doubled
  assert.equal(w.calls.find((c) => c.url.includes("/station/list")).headers.Authorization, "Bearer acc");
  const text = w.lines.join("\n");
  assert.match(text, /WORKER_URL     = https:\/\/deye-monitor-bot\.val\.workers\.dev/);
  assert.ok(text.includes(stored.CACHE_SECRET));                      // shown once, to copy into GitHub
  for (const secret of [TOKEN, GH, "sec1", "pw", stored.TELEGRAM_WEBHOOK_SECRET, stored.GUEST_KEY]) assert.ok(!text.includes(secret));
  assert.equal(out.secrets.length, 13);
}

// ---- wrong answers are re-asked, and nothing is stored before everything checks out
{
  const w = world();
  await setup(w.io(["example.com", "deye-monitor-bot.val.workers.dev", "not-a-token", TOKEN, "Id: 42", "42",
                    "app1", "sec1", "me@example.com", "wrong", "app1", "sec1", "me@example.com", "pw", GH, "99.9", ""]));
  const stored = Object.fromEntries(w.put);
  assert.equal(stored.TELEGRAM_CHAT_ID, "42");
  assert.ok(!("YASNO_GROUP" in stored));                              // unknown group → skipped with Enter
  assert.match(w.lines.join("\n"), /Групи 99\.9 немає[\s\S]*53\.1/);
  assert.match(w.lines.join("\n"), /Deye не пустив: auth invalid/);
}
{
  const w = world({ ghRun: 403 });
  await assert.rejects(setup(w.io([happy[0], TOKEN, "42", "app1", "sec1", "me@example.com", "pw", GH, GH, GH])), /Три невдалі спроби/);
  assert.equal(w.put.length, 0);
  assert.ok(!w.calls.some((c) => c.url.endsWith("/setWebhook")));
  assert.match(w.lines.join("\n"), /Actions: Read and write/);
}
{
  const w = world({ deyeOk: false });
  await assert.rejects(setup(w.io([happy[0], TOKEN, "42", ...Array(3).fill(["a", "s", "e@x.io", "pw"]).flat()])), /Deye Cloud не вдався/);
  assert.equal(w.put.length, 0);
}

// ---- a failing wrangler stops before Telegram is pointed at a half-configured worker
{
  const w = world({ putFails: "DEYE_CLOUD_EMAIL" });
  await assert.rejects(setup(w.io([...happy])), /Не вдалося зберегти DEYE_CLOUD_EMAIL: wrangler: not logged in/);
  assert.ok(!w.calls.some((c) => c.url.endsWith("/setWebhook")));
}

// ---- several inverters: pick one; YASNO down: the group is kept as typed
{
  const w = world({ inverters: ["A111111", "B222222"], groups: null });
  await setup(w.io([happy[0], TOKEN, "42", "app1", "sec1", "me@example.com", "pw", "5", "2", GH, "53.1"]));
  const stored = Object.fromEntries(w.put);
  assert.equal(stored.DEYE_CLOUD_DEVICE_SN, "B222222");
  assert.equal(stored.YASNO_GROUP, "53.1");
  assert.match(w.lines.join("\n"), /не вдалося перевірити групу/);
}

// ---- a worker that was never deployed is reported before a single question is asked
{
  const w = world();
  let asked = 0;
  const io = { ...w.io([...happy]), workerMissing: async () => "workers.api.error.script_not_found [code: 10007]" };
  const ask = io.ask; io.ask = async (...a) => { asked++; return ask(...a); };
  await assert.rejects(setup(io), /ще не опубліковано[\s\S]*npx wrangler deploy[\s\S]*10007/);
  assert.equal(asked, 0);
  assert.equal(w.put.length, 0);
  assert.equal(w.calls.length, 0);
}
{
  const w = world();
  const out = await setup({ ...w.io([...happy]), workerMissing: async () => "" });
  assert.equal(out.secrets.length, 13);
  assert.match(w.lines.join("\n"), /воркер знайдено/);
}

// ---- the account subdomain without the worker's name (what happened live): completed, checked, accepted
{
  const w = world();
  await setup(w.io(["https://val.workers.dev", ...happy.slice(1)]));
  assert.equal(Object.fromEntries(w.put).WORKER_HOST, "deye-monitor-bot.val.workers.dev");
  assert.equal(w.calls.find((c) => c.url.endsWith("/setWebhook")).body.url, "https://deye-monitor-bot.val.workers.dev/telegram");
}
// ---- an address where the worker does not answer is asked again, never stored
{
  const w = world();
  await setup(w.io(["https://other-name.val.workers.dev", ...happy]));
  assert.equal(Object.fromEntries(w.put).WORKER_HOST, "deye-monitor-bot.val.workers.dev");
  assert.match(w.lines.join("\n"), /other-name\.val\.workers\.dev воркер не відповідає/);
}
{
  const w = world();
  await assert.rejects(setup(w.io(Array(3).fill("https://nope.x.workers.dev"))), /Три невдалі спроби/);
  assert.equal(w.put.length, 0);
}

// ---- --finish: only the address, the bot and the hand-over; the Deye and GitHub secrets are left as stored
{
  const w = world();
  const io = { ...w.io(["kv.workers.dev", "https://deye-monitor-bot.val.workers.dev", TOKEN, "42"]), mode: "finish" };
  const questions = [], ask = io.ask;
  io.ask = async (q, o) => { questions.push(q); return ask(q, o); };
  const out = await setup(io);
  assert.deepEqual(out.secrets, ["WORKER_HOST", "TELEGRAM_BOT_TOKEN", "TELEGRAM_CHAT_ID", "TELEGRAM_WEBHOOK_SECRET", "CACHE_SECRET"]);
  assert.ok(!w.calls.some((c) => c.url.includes("deyecloud") || c.url.includes("api.github.com") || c.url.includes("yasno")));
  const stored = Object.fromEntries(w.put);
  const hook = w.calls.find((c) => c.url.endsWith("/setWebhook"));
  assert.equal(hook.body.secret_token, stored.TELEGRAM_WEBHOOK_SECRET);
  const text = w.lines.join("\n");
  assert.ok(text.includes(stored.CACHE_SECRET) && /LIVE_ALERTS    = worker/.test(text));
  assert.equal(questions.length, 4);                                  // address (twice: first one wrong), token, chat id
  assert.match(questions[0], /^1\/2 · Адреса воркера/);
  assert.match(questions[2], /^2\/2 · Токен бота/);
}

console.log("setup tests passed");

// node --loader ./test/html-loader.mjs test/owner-config.test.mjs — the installation settings from
// wrangler.toml [vars] (battery, cut-off, alert levels, inverter limit) reach the live alerts.
import assert from "node:assert/strict";
import worker from "../src/index.js";

const kv = new Map();
let puts = [];
const KV = {
  async get(k, type) { const v = kv.get(k); return v === undefined ? null : type === "json" ? JSON.parse(v) : v; },
  async put(k, v) { kv.set(k, v); puts.push(k); }, async delete(k) { kv.delete(k); },
};
let deyeNow = { v: 230, soc: 90, t: 0, load: 300, dcT: null, acT: null }, sent = [];
globalThis.fetch = async (url, init = {}) => {
  url = String(url);
  const json = (o) => new Response(JSON.stringify(o));
  if (url.includes("/account/token")) return json({ success: true, accessToken: "t", expiresIn: "86400" });
  if (url.includes("/device/latest")) return json({ success: true, deviceDataList: [{ collectionTime: deyeNow.t, dataList: [
    { key: "GridVoltageL1L2", value: String(deyeNow.v) }, { key: "SOC", value: String(deyeNow.soc) },
    { key: "Temperature- Battery", value: "22" }, { key: "BatteryPower", value: "0" },
    { key: "TotalConsumptionPower", value: String(deyeNow.load) },
    ...(deyeNow.dcT === null ? [] : [{ key: "DC Temperature", value: String(deyeNow.dcT) }]),
    ...(deyeNow.acT === null ? [] : [{ key: "AC Temperature", value: String(deyeNow.acT) }])] }] });
  if (url.includes("/device/alertList")) return json({ success: true, alertList: [] });
  if (url.includes("/sendMessage")) { sent.push(JSON.parse(init.body).text); return json({ ok: true }); }
  if (url.includes("/dispatches")) return new Response(null, { status: 204 });
  throw new Error("unexpected " + url);
};
const base = { KV, DEYE_CLOUD_DEVICE_SN: "sn", TELEGRAM_BOT_TOKEN: "b", TELEGRAM_CHAT_ID: "1", CACHE_SECRET: "c",
               GITHUB_REPO: "o/r", GITHUB_TOKEN: "g" };
const own = { ...base, BATTERY_WH: "5120", CUTOFF_SOC: "20", SOC_ALERTS: "40,25", OWNER_INVERTER_W: "5000" };
const tick = async (env, patch) => {
  Object.assign(deyeNow, patch, { t: Date.now() / 1000 });
  const tasks = [];
  await worker.scheduled({ scheduledTime: Date.UTC(2026, 0, 1, 0, 1) }, env, { waitUntil: (p) => tasks.push(p) });
  await Promise.all(tasks);
};
const reset = () => { kv.clear(); sent = []; deyeNow = { v: 230, soc: 90, t: 0, load: 300, dcT: null, acT: null }; };

// 5.12 kWh down to 20 %: (90 − 20) % × 5120 Wh / (300 W + 35 W the inverter uses itself) = 10 h 42 min
await tick(own, {});
await tick(own, { v: 0 });
assert.match(sent.at(-1), /Світло вимкнули[\s\S]*Вистачить ≈ 10 год 42 хв/);
// alert levels 40 and 25 instead of 30 and 15
await tick(own, { v: 0, soc: 45 });
assert.ok(!sent.some((m) => m.includes("поріг")));
await tick(own, { v: 0, soc: 39 });
assert.match(sent.at(-1), /Батарея 39% \(поріг 40%\)/);
await tick(own, { v: 0, soc: 24 });
assert.ok(sent.some((m) => /Батарея 24% \(поріг 25%\)/.test(m)), sent.join("\n---\n"));
// the last-hour warning counts down to 20 % too: (24 − 20) % × 5120 Wh / 335 W = 37 min
assert.match(sent.at(-1), /Батареї залишилось ≈ 37 хв/);
// at the cut-off nothing is left: the estimate never goes below zero
await tick(own, { v: 0, soc: 20 });
assert.ok(!sent.some((m) => /NaN|-\d+ (год|хв)/.test(m)), sent.join("\n---\n"));
// 4.3 kW off-grid is close to a 5 kW inverter's limit (it would not be for the default 6 kW)
await tick(own, { v: 0, soc: 60, load: 4300 });
assert.ok(sent.some((m) => /близько до межі інвертора 5 кВт/.test(m)), sent.join("\n---\n"));

// without the vars the upstream defaults still apply
reset();
await tick(base, {});
await tick(base, { v: 0 });
assert.match(sent.at(-1), /Вистачить ≈ 1 д 4 год/);   // (90 − 10) % × 11800 Wh / 335 W = 28 h 11 min
await tick(base, { v: 0, soc: 39 });
assert.ok(!sent.some((m) => m.includes("поріг")));
await tick(base, { v: 0, soc: 60, load: 4300 });
assert.ok(!sent.some((m) => m.includes("близько до межі")));

// a broken value falls back to the default instead of breaking the alerts
reset();
const broken = { ...base, CUTOFF_SOC: "abc", SOC_ALERTS: "x,,150", OWNER_INVERTER_W: "-5" };
await tick(broken, {});
await tick(broken, { v: 0 });
assert.match(sent.at(-1), /Вистачить ≈ 1 д 4 год/);
await tick(broken, { v: 0, soc: 29 });
assert.match(sent.at(-1), /поріг 30%/);

// guests: their own shared setting, never the owner's; defaults when it is absent
reset();
const guest = { ...base, IS_GUEST: true, BATTERY_WH: "10240", CUTOFF_SOC: "50", SOC_ALERTS: "90,80",
                GUEST_CUTOFF_SOC: "20", GUEST_SOC_ALERTS: "40,25" };
await tick(guest, {});
await tick(guest, { v: 0 });
assert.match(sent.at(-1), /Вистачить ≈ 21 год 24 хв/);   // (90 − 20) % × 10240 Wh / 335 W; the owner's 50 % is ignored
await tick(guest, { v: 0, soc: 85 });
assert.ok(!sent.some((m) => m.includes("поріг")));       // the owner's 90/80 levels are ignored
await tick(guest, { v: 0, soc: 39 });
assert.ok(sent.some((m) => /поріг 40%/.test(m)), sent.join("\n---\n"));
reset();
const plainGuest = { ...base, IS_GUEST: true, BATTERY_WH: "10240", CUTOFF_SOC: "50", SOC_ALERTS: "90,80" };
await tick(plainGuest, {});
await tick(plainGuest, { v: 0 });
assert.match(sent.at(-1), /Вистачить ≈ 1 д \(/);          // (90 − 10) % × 10240 Wh / 335 W = 24 h 27 min: upstream default
await tick(plainGuest, { v: 0, soc: 29 });
assert.ok(sent.some((m) => /поріг 30%/.test(m)), sent.join("\n---\n"));

// the workflow uploads the same self-use figure every 5 minutes: it is written to KV once
reset();
const upload = () => worker.fetch(new Request("https://w/cache", { method: "POST", headers: { "X-Cache-Secret": "c" },
  body: JSON.stringify({ generated_at: 1, items: {}, data: { battery: { self_use_w: 41 } } }) }), base, { waitUntil() {} });
puts = [];
assert.equal((await upload()).status, 200);
assert.equal((await upload()).status, 200);
assert.equal(puts.filter((k) => k === "self_use_w").length, 1);
assert.equal(kv.get("self_use_w"), "41");
assert.equal(puts.filter((k) => k === "reports").length, 2);

// this SG06LP1 reports "DC Temperature" as a constant −41 °C (cause not established): the AC sensor is used instead
reset();
const statusText = async (env) => {
  const before = sent.length, tasks = [];
  const r = await worker.fetch(new Request("https://w/telegram", { method: "POST",
    headers: { "X-Telegram-Bot-Api-Secret-Token": "hook" },
    body: JSON.stringify({ message: { chat: { id: 1 }, text: "/status" } }) }), env, { waitUntil: (p) => tasks.push(p) });
  assert.equal(r.status, 200);
  await Promise.all(tasks);
  return sent.slice(before).join("\n");
};
const hooked = { ...own, TELEGRAM_WEBHOOK_SECRET: "hook" };
await tick(hooked, { dcT: -41, acT: 36.2 });
let text = await statusText(hooked);
assert.match(text, /інвертор 36 °C/);
assert.ok(!text.includes("-41") && !text.includes("−41"), text);
// the overheat alert follows the sensor that exists
await tick(hooked, { dcT: -41, acT: 91 });
assert.ok(sent.some((m) => /Інвертор нагрівся до 91°/.test(m)), sent.join("\n---\n"));
// both sensors real: the hotter one counts, as before for models that have both
reset();
await tick(hooked, { dcT: 48, acT: 41 });
assert.match(await statusText(hooked), /інвертор 48 °C/);
// no usable sensor: no temperature line and no alert
reset();
await tick(hooked, { dcT: -41, acT: null });
text = await statusText(hooked);
assert.ok(!/інвертор -?\d/.test(text), text);

console.log("owner config tests passed");

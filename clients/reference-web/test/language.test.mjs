// UI language (server session 55, list 55 item 4): core/texts.js (English, the base) and core/locale-de.js (German)
// complete in both languages, every key used exists, choice by browser and switch, core texts in English.
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import { t, TEXTS, setLanguage, language, browserLanguage, decimal, locale, codeText, LANGUAGES } from "../core/language.js";
import { ingestState, pairingEnd, converterLines } from "../core/setup.js";
import { metadataLines, dateText, offsetText, matchHint } from "../core/catalog.js";
import { ProtocolError } from "../core/connection.js";
import { restartAnnouncement, buttonName } from "../core/keyboard.js";
import { textTrackText } from "../core/text-tracks.js";

const get = (path) => readFileSync(new URL(path, import.meta.url), "utf8");
const app = get("../app.js");
const html = get("../index.html");
const core = readdirSync(new URL("../core/", import.meta.url)).filter((f) => f.endsWith(".js") && f !== "texts.js" && f !== "locale-de.js")
  .map((f) => [f, get(`../core/${f}`)]);

test("en and de have the same keys, the same placeholders and markers", () => {
  assert.deepEqual(LANGUAGES, ["en", "de"]);
  assert.deepEqual(Object.keys(TEXTS.en).sort(), Object.keys(TEXTS.de).sort());
  const placeholder = (v) => (typeof v === "string" ? [...v.matchAll(/\{([A-Za-z_0-9]+)\}/g)].map((m) => m[1]).sort() : "fn");
  const marker = (v) => (typeof v === "string" ? [...v.matchAll(/\{(a|code):([^|}]*)/g)].map((m) => `${m[1]}:${m[2]}`).sort() : "fn");
  for (const k of Object.keys(TEXTS.en)) {
    assert.deepEqual(placeholder(TEXTS.en[k]), placeholder(TEXTS.de[k]), k);
    assert.deepEqual(marker(TEXTS.en[k]), marker(TEXTS.de[k]), k);
    assert.ok(String(TEXTS.en[k]).trim() !== "", `${k} empty`);
    assert.ok(String(TEXTS.de[k]).trim() !== "", `${k} empty (de)`);
  }
});

test("the English texts contain no German leftovers", () => {
  for (const [k, v] of Object.entries(TEXTS.en)) {
    if (typeof v !== "string") continue;
    assert.doesNotMatch(v, /[äöüÄÖÜß]|\b(der|die|und|nicht|bitte|noch)\b/, k);   // language-check: german-data
  }
});

test("every key used is in core/texts.js", () => {
  const used = new Set();
  for (const [, src] of [["app.js", app], ...core]) {
    for (const m of src.matchAll(/\btx?\("([a-z_0-9]+\.[a-z_0-9.]+)"/g)) used.add(m[1]);
  }
  for (const m of html.matchAll(/\sdata-t(?:-[a-z-]+)?="([^"]+)"/g)) used.add(m[1]);
  assert.ok(used.size > 300, `only ${used.size} found`);
  const missing = [...used].filter((k) => !(k in TEXTS.en));
  assert.deepEqual(missing, []);
});

test("guard: app.js calls the texts only as tx() (t is often a local variable there)", () => {
  // found in server session 55: two leftover t("status…") threw "t is not defined" at startup
  const withoutComments = app.replace(/\/\/.*$/gm, "");
  assert.doesNotMatch(withoutComments, /(^|[^\w.$])t\("/m);
  assert.match(app, /import \{[^}]*\bt as tx\b[^}]*\} from "\.\/core\/language\.js"/);
});

test("choice: browser, switch, unknown language", () => {
  assert.equal(browserLanguage(["en-GB", "de-DE"]), "en");
  assert.equal(browserLanguage(["de-AT", "en"]), "de");
  assert.equal(browserLanguage(["fr-FR", "en-US"]), "en");
  assert.equal(browserLanguage(["fr-FR"]), "en");
  assert.equal(browserLanguage([]), "en");
  assert.equal(setLanguage("en"), "en");
  assert.equal(setLanguage("xx"), browserLanguage());
  assert.equal(setLanguage(null), browserLanguage());
  setLanguage("de");
  assert.equal(language(), "de");
  setLanguage("en");
});

test("t(): placeholders, a missing text falls back to English and then to the key", () => {
  assert.equal(t("setupstep.paired", { device: "Fernseher" }, "de"), "Fernseher ist gekoppelt.");   // language-check: german-data
  assert.equal(t("setupstep.paired", { device: "TV" }, "en"), "TV is paired.");
  assert.equal(t("does.not.exist", null, "de"), "does.not.exist");
  assert.equal(codeText("setupstep.kind_", "tv", null, "en"), "TV");
  assert.equal(codeText("setupstep.kind_", "new_in_v2", null, "en"), "new_in_v2");
  assert.equal(decimal(758.64, 1, "de"), "758,6");
  assert.equal(decimal(758.64, 1, "en"), "758.6");
  assert.equal(locale("en"), "en-GB");
  assert.equal(locale("de"), "de-DE");
});

test("core texts in English", () => {
  setLanguage("en");
  try {
    assert.match(ingestState({ ingest: { running_since: "x", step: "tech", tech_done: 3, tech_total: 9 } }, { title: 4 }).text,
      /^Scanning: is reading the technical details of the films \(3 of 9\), 4 titles so far\./);
    assert.equal(ingestState({ ingest: { last: "b" } }, { before: "a", title: 0 }).text.startsWith("Scanning finished, but no films"), true);
    assert.equal(pairingEnd({ device_name: "Living room", device_kind: "tv" }, "paired"), "Living room (TV) is paired.");
    assert.deepEqual(converterLines({ conversion_per_day: null })[0], ["Convert only at night", "no, any time"]);
    const lines = Object.fromEntries(metadataLines({ director: ["A"], runtime: 6720, fsk: 0, release_date: "1982-06-25" }));
    assert.deepEqual(Object.keys(lines), ["Director", "Running time", "Released", "FSK (German age rating)"]);
    assert.equal(lines.Released, "25 June 1982");
    assert.equal(lines["FSK (German age rating)"], "no age restriction");
    assert.equal(dateText("1999"), "1999");
    assert.equal(offsetText({ audio_ms: -120, subtitle_ms: 500 }), "Audio −120 ms · Subtitles +500 ms");
    assert.equal(matchHint("typo"), "similar spelling");
    assert.equal(new ProtocolError(401, {}).hint, "Token invalid or revoked – please pair again.");
    assert.equal(restartAnnouncement(5, null, "x"), "The server is reachable again.");
    assert.equal(buttonName("job", "Retry", { id: 7, kind: "convert_video" }), "Retry: job 7 (convert_video)");
    assert.equal(textTrackText({ label: "", language: "en", forced: true }), "en (forced)");
  } finally {
    setLanguage("en");
  }
});

test("index.html: switch in the header, texts with keys, English text as the default without script", () => {
  assert.match(html, /<html lang="en">/);
  assert.match(html, /<select id="language"><\/select>/);
  assert.match(html, /data-t="header\.language"/);
  // the text in the HTML is the English one (so the page reads like that before app.js runs)
  for (const m of html.matchAll(/<(\w+)[^>]*\sdata-t="([^"]+)"[^>]*>([^<]*)</g)) {
    const [, , k, text] = m;
    if (!text.trim() || typeof TEXTS.en[k] !== "string" || /\{(a|code):/.test(TEXTS.en[k])) continue;
    const eng = (x) => x.replace(/\s+/g, " ").trim();
    assert.equal(eng(text), eng(TEXTS.en[k]), k);
  }
});

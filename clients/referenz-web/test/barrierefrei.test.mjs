// Barrierefreiheit im echten Browser (Server-Sitzung 50, Auftrag 44 Punkt 2): node --test test/*.test.mjs
//
// Startet einen Wegwerf-Server (frisches Datenverzeichnis, ohne TLS auf 127.0.0.1, Kopie zweier Testmedien als Quelle),
// richtet ihn ueber /web/ ein wie ein Nutzer und prueft jede Ansicht (Einrichtung, Koppeln, Server, Quellen mit
// geoeffneter Quelle, Titelliste, Titel, Auftraege, Einstellungen mit Sicherung, Pruefen) zweifach:
//
// 1. axe-core (WCAG 2.2 A und AA, dazu best-practice): Namen, Rollen, Kontraste (hell und dunkel), Live-Regionen,
//    Ueberschriften, Landmarken. Jeder Verstoss ist ein Fehler.
// 2. Reiner Tastatur-Durchgang: Tab vom Anfang der Seite bis hinaus (keine Falle), jedes Ziel sichtbar, mit Namen und
//    sichtbarem Fokus, in der Reihenfolge des Dokuments; Umschalt-Tab genau rueckwaerts; Enter auf einem Bereich fuehrt
//    zur Ueberschrift der Ansicht; Escape schliesst Details und die geoeffnete Quelle.
//
// Test-Abhaengigkeiten nur hier (test/package.json, `npm ci` in test/): playwright-core (Apache-2.0) steuert Chromium,
// axe-core (MPL-2.0) prueft; beides nie Teil des Web-Clients oder des Servers (Begruendung docs/offen.md). Fehlen sie,
// der Browser oder der Server-Bau, wird der Test uebersprungen, mit BARRIEREFREI_PFLICHT=1 (CI) ist das ein Fehler.
// Server: CINEVIA_SERVER (oder FILMHORT_SERVER) oder .build/debug bzw. .build/release im Repo. Ausgabe der Befunde: BARRIEREFREI_ZEIGEN=1.
import { test, before, after } from "node:test";
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import { execFileSync, spawn } from "node:child_process";
import { cpSync, existsSync, mkdtempSync, mkdirSync, readdirSync, readFileSync, rmSync, openSync, writeFileSync } from "node:fs";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const repo = fileURLToPath(new URL("../../../", import.meta.url));
const pflicht = process.env.BARRIEREFREI_PFLICHT === "1";
const zeigen = process.env.BARRIEREFREI_ZEIGEN === "1";

// MARK: Voraussetzungen

let chromium = null, axeQuelle = null, fehlt = null;
try {
  const require = createRequire(import.meta.url);
  ({ chromium } = require("playwright-core"));
  axeQuelle = readFileSync(require.resolve("axe-core/axe.min.js"), "utf8");
} catch (e) {
  fehlt = `playwright-core oder axe-core fehlt (cd test && npm ci): ${e.message.split("\n")[0]}`;
}
// der Browser: gleich starten, dann weiss der Test, ob er laufen kann
let browser = null;
if (!fehlt) {
  try { browser = await chromium.launch(); }
  catch (e) { fehlt = `Chromium startet nicht (npx playwright-core install chromium-headless-shell): ${e.message.split("\n")[0]}`; }
}
const programm = process.env.CINEVIA_SERVER || process.env.FILMHORT_SERVER
  || [".build/debug/cinevia-server", ".build/release/cinevia-server"].map((p) => join(repo, p)).find((p) => existsSync(p));
if (!fehlt && !programm) fehlt = "cinevia-server nicht gebaut (swift build --product cinevia-server) und CINEVIA_SERVER leer";
const ueberspringen = fehlt && !pflicht ? fehlt : false;
// Einreihen (DVD im Abbild) nur mit den erzeugten Testmedien und hdiutil; die CI hat beides nicht
const mitDvd = process.env.BARRIEREFREI_OHNE_DVD !== "1" && process.platform === "darwin" && existsSync(join(repo, "pruefen/testmedien/dvd-pal-untertitel/VIDEO_TS"));
const ohneDvd = mitDvd ? false : "ohne DVD-Abbild (pruefen/testmedien.sh und hdiutil fehlen)";

// MARK: Wegwerf-Server

let server = null, arbeit = null, quelle = null, basis = null;

function freierPort() {
  return new Promise((ok, schlecht) => {
    const s = createServer().listen(0, "127.0.0.1", () => { const p = s.address().port; s.close(() => ok(p)); });
    s.on("error", schlecht);
  });
}

async function warteBis(bedingung, ms, was) {
  const ende = Date.now() + ms;
  let letzter = null;
  while (Date.now() < ende) {
    try { const r = await bedingung(); if (r) return r; } catch (e) { letzter = e; }
    await new Promise((r) => setTimeout(r, 200));
  }
  throw new Error(`${was}: nach ${ms} ms nicht erreicht${letzter ? ` (${letzter.message})` : ""}`);
}

async function api(methode, pfad, token, json) {
  const r = await fetch(`${basis}/api/v1${pfad}`, {
    method: methode,
    headers: { ...(token ? { Authorization: `Bearer ${token}` } : {}), ...(json ? { "Content-Type": "application/json" } : {}) },
    body: json ? JSON.stringify(json) : undefined,
    signal: AbortSignal.timeout(10000),
  });
  const text = await r.text();
  return { status: r.status, daten: text ? JSON.parse(text) : null };
}

before(async () => {
  if (fehlt) { await browser?.close(); if (pflicht) throw new Error(fehlt); return; }
  arbeit = mkdtempSync(join(tmpdir(), "filmhort-barrierefrei-"));
  quelle = join(arbeit, "filme");
  mkdirSync(join(quelle, "DVD"), { recursive: true });
  // zwei kleine Dateien aus dem Repo (Fuzzdaten des Kerns, eingecheckt): Titelliste, Titel, Abspielen (MP4 mit AAC
  // spielt auch Chromium). Die DVD-Teile brauchen die erzeugten Testmedien (pruefen/testmedien.sh, nicht im Repo).
  const fuzz = join(repo, "FilmhortKern/Tests/FilmhortKernTests/Fuzzdaten");
  cpSync(join(fuzz, "klein.mp4"), join(quelle, "Probe (2001).mp4"));
  cpSync(join(fuzz, "klein.ts"), join(quelle, "Zweite Probe (2002).ts"));
  if (mitDvd) {
    cpSync(join(repo, "pruefen/testmedien/dvd-pal-zwei-kapitel"), join(quelle, "DVD/Kapitelprobe (2003)"), { recursive: true });
    // DVD als Abbild (nur damit gibt es video_umwandeln und "Einreihen" hat einen Treffer); hdiutil gibt es nur auf macOS
    execFileSync("hdiutil", ["makehybrid", "-quiet", "-iso", "-udf", "-default-volume-name", "ABBILDPROBE", "-o",
      join(quelle, "DVD/Abbildprobe (2004).iso"), join(repo, "pruefen/testmedien/dvd-pal-untertitel")], { timeout: 60000 });
  }
  const port = await freierPort();
  basis = `http://127.0.0.1:${port}`;
  const log = openSync(join(arbeit, "server.log"), "w");
  // aus dem Repo gestartet: /web/ kommt aus clients/referenz-web (Web.ordner)
  server = spawn(programm, ["starten", "--daten", join(arbeit, "daten"), "--port", String(port), "--adresse", "127.0.0.1",
    "--ohne-tls", "--ohne-bonjour"], { cwd: repo, stdio: ["ignore", log, log] });
  await warteBis(async () => (await api("GET", "/server")).status === 200, 30000, "Server antwortet");
});

after(async () => {
  await browser?.close().catch(() => {});
  if (server && server.exitCode === null) {
    server.kill("SIGTERM");
    await Promise.race([new Promise((r) => server.once("exit", r)), new Promise((r) => setTimeout(r, 5000))]);
    if (server.exitCode === null) server.kill("SIGKILL");
  }
  if (arbeit) rmSync(arbeit, { recursive: true, force: true });
});

// MARK: Pruefungen im Browser

const AXE_REGELN = ["wcag2a", "wcag2aa", "wcag21a", "wcag21aa", "wcag22aa", "best-practice"];

/** axe-core auf der aktuellen Seite; Verstoesse als Zeilen "regel: ziel (text)". */
async function axe(seite, was) {
  if (!(await seite.evaluate(() => !!window.axe))) await seite.addScriptTag({ content: axeQuelle });
  const v = await seite.evaluate(async (tags) => {
    const r = await window.axe.run(document, { runOnly: { type: "tag", values: tags }, resultTypes: ["violations", "incomplete"] });
    return {
      verstoesse: r.violations.flatMap((x) => x.nodes.map((n) => `${x.id} [${x.impact}]: ${n.target.join(" ")} - ${n.failureSummary.split("\n").slice(1, 2).join("").trim()}`)),
      unvollstaendig: r.incomplete.map((x) => `${x.id} (${x.nodes.map((n) => `${n.target.join(" ")}: ${(n.any[0]?.message || "").slice(0, 90)}`).join("; ")})`),
      geprueft: r.passes.length,
    };
  }, AXE_REGELN);
  if (zeigen) console.log(`${Math.round(performance.now() / 1000)} s axe ${was}: ${v.geprueft} Regeln bestanden, ${v.verstoesse.length} Verstoesse, unklar: ${v.unvollstaendig.join(" ") || "-"}${v.verstoesse.length ? `\n  ${v.verstoesse.join("\n  ")}` : ""}`);
  return v.verstoesse;
}

/** Hell und dunkel (prefers-color-scheme): Kontraste haengen am Farbschema. */
async function axeBeideSchemata(seite, was) {
  const v = await axe(seite, `${was} hell`);
  await seite.emulateMedia({ colorScheme: "dark" });
  const d = (await axe(seite, `${was} dunkel`)).filter((z) => z.startsWith("color-contrast")).map((z) => `dunkel: ${z}`);
  await seite.emulateMedia({ colorScheme: "light" });
  return [...v, ...d];
}

/** Beschreibung des fokussierten Elements: Ort im Dokument, sichtbarer Fokus, verborgen; markiert es fuer `rolleUndName`. */
function fokusBeschreibung() {
  document.querySelector("[data-pw-fokus]")?.removeAttribute("data-pw-fokus");
  const e = document.activeElement;
  if (!e || e === document.body || e === document.documentElement) return null;
  e.setAttribute("data-pw-fokus", "");
  const alle = Array.from(document.querySelectorAll("*"));
  const r = e.getBoundingClientRect();
  const s = getComputedStyle(e);
  const ring = (s.outlineStyle !== "none" && parseFloat(s.outlineWidth) >= 1) || (s.boxShadow && s.boxShadow !== "none");
  const verborgen = e.closest("[hidden]");
  return {
    ziel: `${e.tagName.toLowerCase()}${e.id ? `#${e.id}` : ""}${e.getAttribute("href") ? `[href="${e.getAttribute("href")}"]` : ""}`,
    ort: alle.indexOf(e), sichtbar: r.width > 0 && r.height > 0 && s.visibility !== "hidden",
    ring, fokusSichtbar: e.matches(":focus-visible"),
    verborgen: verborgen ? `${verborgen.tagName.toLowerCase()}${verborgen.id ? `#${verborgen.id}` : ""}` : null,
  };
}

/** Rolle und Name, wie der Browser sie Hilfsmitteln gibt (Zugaenglichkeitsbaum, nicht textContent). */
async function rolleUndName(seite) {
  // <summary>: Chromium fuehrt es als DisclosureTriangle, das ariaSnapshot nicht nennt; Name ist der Text
  const summary = await seite.evaluate(() => document.activeElement?.matches("summary") ? document.activeElement.textContent.trim() : null);
  if (summary !== null) return { rolle: "disclosure", name: summary };
  // 15 s statt 2 s (Server-Sitzung 66): unter CI-Last (31738) lief die Lesung ab, und der leere Text wurde zu "ohne
  // Namen/Rolle" beim statischen Link #/server. Ein Element ohne Namen liefert sofort `- link`, die Grenze aendert
  // daran nichts; scheitert das Lesen trotzdem, sagt der Befund das statt einen fehlenden Namen zu melden.
  let fehler = null;
  const s = await seite.locator("[data-pw-fokus]").ariaSnapshot({ timeout: 15000 }).catch((e) => { fehler = e; return ""; });
  if (fehler) return { rolle: null, name: "", nichtGelesen: String(fehler.message ?? fehler).split("\n")[0] };
  // erste Zeile: `- button "Name"`, mit ": " im Namen YAML-gequotet: `- 'button "Abbrechen: Auftrag auf-1"'`
  // (dahinter ggf. `: Text`)
  let z = s.split("\n")[0].replace(/^- /, "");
  const q = z.match(/^'((?:[^']|'')*)'/);
  z = q ? q[1].replace(/''/g, "'") : z.replace(/:( .*)?$/, "");
  const m = z.match(/^([a-z]+)(?: "(.*)")?/);
  if (!m && zeigen) console.log(`ariaSnapshot nicht gelesen: ${JSON.stringify(s.slice(0, 200))}`);
  return { rolle: m?.[1] ?? null, name: (m?.[2] ?? "").replace(/\\"/g, '"').trim() };
}

/**
 * Tab von oben bis hinaus. Liefert die Ziele der Reihe nach und die Befunde: Falle (nach hoechstens 150 Schritten
 * nicht hinaus), unsichtbares Ziel, Ziel ohne Rolle oder Namen, Ziel in einem Bereich mit `hidden` (CSS mit `display`
 * hebt `hidden` auf), kein sichtbarer Fokus, Sprung gegen die Reihenfolge des Dokuments; Umschalt-Tab muss dieselben
 * Ziele rueckwaerts treffen.
 */
async function tastaturRunde(seite, was) {
  // Startpunkt ganz oben: ein Anker mit tabindex -1 vor allem anderen, nach dem ersten Tab wieder weg
  await seite.evaluate(() => {
    window.getSelection()?.removeAllRanges();
    const a = document.createElement("span"); a.id = "pw-anfang"; a.tabIndex = -1; document.body.prepend(a); a.focus();
  });
  const vor = [], befunde = [];
  let hinaus = false;
  for (let i = 0; i < 150; i++) {
    await seite.keyboard.press("Tab");
    if (i === 0) await seite.evaluate(() => document.getElementById("pw-anfang")?.remove());
    const f = await seite.evaluate(fokusBeschreibung);
    if (!f) { hinaus = true; break; }
    if (vor.length && f.ziel === vor[0].ziel && f.ort === vor[0].ort) break;   // rundherum (Chromium kann am Ende wieder oben anfangen)
    const davor = vor[vor.length - 1];
    if (davor && f.ort === davor.ort) continue;   // Bedienelemente im Shadow-DOM (video controls): ein Ziel
    Object.assign(f, await rolleUndName(seite));
    vor.push(f);
    if (i === 149) befunde.push(`Falle: nach 150 Tabs noch in der Seite (${f.ziel})`);
  }
  if (!hinaus && vor.length < 150) befunde.push("Tab verlaesst die Seite nicht, sondern faengt oben wieder an");
  for (const [i, f] of vor.entries()) {
    if (!f.sichtbar) befunde.push(`unsichtbares Ziel: ${f.ziel}`);
    if (f.nichtGelesen) befunde.push(`Rolle und Name nicht gelesen: ${f.ziel} (${f.nichtGelesen})`);
    else {
      if (!f.name) befunde.push(`ohne Namen: ${f.ziel} (${f.rolle})`);
      if (!f.rolle || f.rolle === "generic") befunde.push(`ohne Rolle: ${f.ziel}`);
    }
    if (f.verborgen) befunde.push(`erreichbar, obwohl in ${f.verborgen} mit hidden: ${f.ziel}`);
    if (!f.ring || !f.fokusSichtbar) befunde.push(`Fokus nicht sichtbar: ${f.ziel}`);
    if (i > 0 && f.ort <= vor[i - 1].ort) befunde.push(`Reihenfolge: ${f.ziel} nach ${vor[i - 1].ziel}`);
  }
  // rueckwaerts vom letzten Ziel
  const zurueck = [];
  if (vor.length > 1 && hinaus) {
    // von ausserhalb der Seite: der erste Umschalt-Tab kommt auf das letzte Ziel
    for (let i = 0, schritte = 0; i < vor.length && schritte < 150; i++, schritte++) {
      await seite.keyboard.press("Shift+Tab");
      const f = await seite.evaluate(fokusBeschreibung);
      if (!f) break;
      if (zurueck[zurueck.length - 1]?.ort === f.ort) { i--; continue; }   // noch im Shadow-DOM desselben Ziels
      zurueck.push(f);
    }
    const soll = vor.slice().reverse();
    if (zurueck.map((f) => f.ort).join() !== soll.map((f) => f.ort).join()) {
      befunde.push(`Umschalt-Tab anders: ${zurueck.map((f) => f.ziel).join(" ")} statt ${soll.map((f) => f.ziel).join(" ")}`);
    }
  }
  if (zeigen) console.log(`Tab ${was}: ${vor.map((f) => `${f.ziel} ${f.rolle} "${f.name.slice(0, 40)}"`).join(" | ")}${befunde.length ? `\n  ${befunde.join("\n  ")}` : ""}`);
  return { ziele: vor, befunde };
}

async function zeigeAnsicht(seite, hash, ansicht, bereit, ms = 15000) {
  await seite.evaluate((h) => { location.hash = h; }, hash);
  try {
    await seite.waitForFunction((a) => window.referenzWeb?.zustand?.()?.ansicht === a, ansicht, { timeout: 10000 });
    if (bereit) await seite.waitForFunction(bereit, null, { timeout: ms });
  } catch (e) { throw new Error(`${hash}: ${e.message.split("\n")[0]}`); }
  await seite.waitForTimeout(300);
}

async function warteZugaenglich(seite, ansicht) {
  return seite.evaluate(() => window.referenzWeb.zugaenglichkeit()).then((z) => {
    assert.equal(z.ansicht, ansicht);
    return z;
  });
}

// MARK: Ablauf

test("Web-Client: jede Ansicht ohne axe-Verstoss und mit der Tastatur bedienbar", { skip: ueberspringen, timeout: 240000 }, async (t) => {
  const kontext = await browser.newContext({ locale: "de-DE", viewport: { width: 1280, height: 900 } });
  const seite = await kontext.newPage();
  const konsole = [];
  seite.on("pageerror", (e) => konsole.push(e.message));
  const alle = {};

  // Einrichtung: frischer Server, die Seite fuehrt selbst hin
  await seite.goto(`${basis}/web/`);
  await seite.waitForFunction(() => window.referenzWeb?.zustand?.()?.ansicht === "einrichtung", null, { timeout: 15000 });
  alle["Einrichtung (Zugang)"] = { axe: await axeBeideSchemata(seite, "Einrichtung"), tab: (await tastaturRunde(seite, "Einrichtung")).befunde };

  // Zugang nur mit der Tastatur anlegen: Fokus ins Namensfeld, Enter schickt ab, Fokus steht danach auf Schritt 2
  await seite.focus("#einrichtung-name");
  await seite.keyboard.press("Enter");
  await seite.waitForFunction(() => !document.getElementById("einrichtung-weiter").hidden, null, { timeout: 10000 });
  await t.test("Enter legt den Zugang an, Fokus auf Schritt 2, Meldung vorgelesen", async () => {
    await seite.waitForFunction(() => document.activeElement?.id === "einrichtung-ordner", null, { timeout: 5000 });
    await warteZugaenglich(seite, "einrichtung");
    // vorlesen() leert die Region und setzt den Text 50 ms spaeter
    await seite.waitForFunction(() => /Zugang angelegt/.test(document.getElementById("vorlesen").textContent), null, { timeout: 3000 });
  });
  const token = await seite.evaluate(() => JSON.parse(localStorage.getItem("referenz-web.verbindung")).token);
  assert.ok(token?.startsWith("mh1_"));

  // Quelle ueber die API (die Laufwerke dieses Rechners bleiben unberuehrt), dann warten bis zwei Titel da sind
  const q = await api("POST", "/quellen", token, { pfad: quelle });
  assert.ok(q.status === 201 || q.status === 200, `POST /quellen: ${q.status} ${JSON.stringify(q.daten)}`);
  let katalog = [];
  await warteBis(async () => {
    katalog = ((await api("GET", "/titel?limit=50", token)).daten?.eintraege ?? []).map((x) => x.titel);
    return ["Probe", "Zweite Probe"].every((n) => katalog.includes(n));
  }, 60000, "Probe und Zweite Probe im Katalog").catch((e) => assert.fail(`${e.message}; Katalog: ${katalog.join(", ")}`));
  await seite.reload();
  await seite.waitForFunction(() => window.referenzWeb?.zustand?.()?.ansicht, null, { timeout: 15000 });
  await zeigeAnsicht(seite, "#/einrichtung", "einrichtung", () => document.querySelectorAll("#einrichtung-laufwerke li").length > 0, 90000);
  alle["Einrichtung (Schritte 2 bis 4)"] = { axe: await axeBeideSchemata(seite, "Einrichtung 2"), tab: (await tastaturRunde(seite, "Einrichtung 2")).befunde };

  // Titelliste
  await zeigeAnsicht(seite, "#/", "liste", () => document.querySelectorAll("#titelliste li button").length >= 2);
  alle.Titelliste = { axe: await axeBeideSchemata(seite, "Titelliste"), tab: (await tastaturRunde(seite, "Titelliste")).befunde };

  // Titel: aus der Liste mit Enter oeffnen
  await seite.locator("#titelliste li button", { hasText: "Probe (2001)" }).first().focus();   // MP4 mit AAC: Chromium spielt es
  await seite.keyboard.press("Enter");
  await seite.waitForFunction(() => window.referenzWeb.zustand().ansicht === "titel" && document.getElementById("titel-name").textContent.trim(), null, { timeout: 10000 });
  await seite.waitForTimeout(300);
  await t.test("Enter auf einem Titel: Fokus auf seine Ueberschrift", async () => {
    await seite.waitForFunction(() => document.activeElement?.id === "titel-name", null, { timeout: 5000 });
  });
  alle.Titel = { axe: await axeBeideSchemata(seite, "Titel"), tab: (await tastaturRunde(seite, "Titel")).befunde };
  // Abspielen mit Enter: Angebot oder Player (Chromium hat kein HLS; was es zeigt, muss trotzdem zugaenglich sein)
  await seite.focus("#abspielen");
  await seite.keyboard.press("Enter");
  await seite.waitForFunction(() => !document.getElementById("player-bereich").hidden || !document.getElementById("angebot").hidden
    || !document.getElementById("meldung").hidden, null, { timeout: 15000 });
  await seite.waitForTimeout(1000);
  await t.test("Abspielen ohne Angebot fuer diesen Browser: vorgelesen, Fokus bleibt auf Abspielen", async () => {
    if (!/Nicht abspielbar/.test(await seite.locator("#angebot").innerText())) return;   // ein Browser, der es spielt
    await seite.waitForFunction(() => /Nicht abspielbar/.test(document.getElementById("vorlesen").textContent), null, { timeout: 3000 });
    assert.equal(await seite.evaluate(() => document.activeElement?.id), "abspielen");
  });
  if (zeigen) console.log(`Abspielen: ${JSON.stringify(await seite.evaluate(() => { const z = window.referenzWeb.zustand(); return { angebot: z.angebot, meldung: z.meldung, video: z.video && { readyState: z.video.readyState, fehler: z.video.fehler }, player: !document.getElementById("player-bereich").hidden, angebotText: document.getElementById("angebot").innerText.slice(0, 300), titel: z.titel, browser: z.browser }; }))}`);
  alle["Titel (Abspielen)"] = { axe: await axeBeideSchemata(seite, "Titel abspielen"), tab: (await tastaturRunde(seite, "Titel abspielen")).befunde };

  // Pruefen (moeglicherweise gleiche Filme)
  await zeigeAnsicht(seite, "#/pruefen", "pruefen", () => document.getElementById("pruefen-stand").textContent.trim());
  alle.Pruefen = { axe: await axeBeideSchemata(seite, "Pruefen"), tab: (await tastaturRunde(seite, "Pruefen")).befunde };

  // Auftraege
  await zeigeAnsicht(seite, "#/auftraege", "auftraege", () => document.querySelectorAll("#uebersicht dt").length > 0);
  alle.Auftraege = { axe: await axeBeideSchemata(seite, "Auftraege"), tab: (await tastaturRunde(seite, "Auftraege")).befunde };

  // Einreihen nur mit der Tastatur (die DVD im Abbild laesst sich umwandeln): Vorschau, Escape verwirft, Einreihen legt an
  seite.on("dialog", (d) => d.accept());   // "1 Aufträge video_umwandeln anlegen?": Enter bestaetigt
  await t.test("Einreihen: Vorschau mit Enter, Fokus auf Einreihen, Escape verwirft, Einreihen legt an",
    { skip: ohneDvd }, async () => {
      const vorgelesen = (muster) => seite.waitForFunction((m) => new RegExp(m).test(document.getElementById("vorlesen").textContent), muster, { timeout: 5000 });
      await seite.focus("#einreihen-vorschau");
      await seite.keyboard.press("Enter");
      await seite.waitForFunction(() => !document.getElementById("einreihung").hidden, null, { timeout: 10000 });
      const ergebnis = await seite.evaluate(() => document.getElementById("einreihung").innerText);
      await seite.waitForFunction(() => document.activeElement?.id === "einreihen-los", null, { timeout: 3000 })
        .catch(() => assert.fail(`Fokus nicht auf "Einreihen"; Vorschau: ${ergebnis}`));
      await vorgelesen("wuerden angelegt|würden angelegt");
      await seite.keyboard.press("Escape");
      await seite.waitForFunction(() => document.getElementById("einreihung").hidden && document.activeElement?.id === "einreihen-vorschau", null, { timeout: 5000 });
      await vorgelesen("Vorschau verworfen");
      await seite.keyboard.press("Enter");
      await seite.waitForFunction(() => document.activeElement?.id === "einreihen-los", null, { timeout: 10000 });
      await seite.keyboard.press("Enter");
      await seite.waitForFunction(() => document.querySelectorAll("#auftraege li button").length > 0, null, { timeout: 10000 });
    });
  if (mitDvd) alle["Auftraege (mit Auftrag)"] = { axe: await axeBeideSchemata(seite, "Auftraege 2"), tab: (await tastaturRunde(seite, "Auftraege 2")).befunde };

  // Einstellungen mit Sicherung
  await zeigeAnsicht(seite, "#/einstellungen", "einstellungen", () => document.querySelector("#form-einstellungen .herkunft").textContent.trim());
  alle.Einstellungen = { axe: await axeBeideSchemata(seite, "Einstellungen"), tab: (await tastaturRunde(seite, "Einstellungen")).befunde };
  await t.test("Speichern mit Enter: Meldung vorgelesen", async () => {
    await seite.fill("#e-sicherung_taeglich", "04:15");
    await seite.focus("#e-sicherung_taeglich");
    await seite.keyboard.press("Enter");
    await seite.waitForFunction(() => /Gespeichert|gespeichert/.test(document.getElementById("vorlesen").textContent + document.getElementById("vorlesen-dringend").textContent), null, { timeout: 10000 });
  });

  // Server (Stand, Fortschritt mit Sicherung)
  await zeigeAnsicht(seite, "#/server", "server", () => document.querySelectorAll("#server-stand dt").length > 0);
  alle.Server = { axe: await axeBeideSchemata(seite, "Server"), tab: (await tastaturRunde(seite, "Server")).befunde };

  // Kopplung (Server-Sitzung 86): ein Geraet meldet sich, die Seite zeigt Code, Kennung und "Freigeben"; danach steht
  // der Hinweis oben auf den anderen Seiten (die folgenden Pruefungen sehen ihn mit)
  await seite.evaluate(() => fetch("/api/v1/pairing", { method: "POST", headers: { "content-type": "application/json" },
    body: JSON.stringify({ geraet_name: "Probe-TV", geraet_art: "tv", plattform: "tvos" }) }));
  await zeigeAnsicht(seite, "#/kopplung", "kopplung", () => document.querySelectorAll("#kopplung-liste li button").length > 0);
  alle.Kopplung = { axe: await axeBeideSchemata(seite, "Kopplung"), tab: (await tastaturRunde(seite, "Kopplung")).befunde };

  // Quellen, dann eine Quelle mit Enter oeffnen, Escape schliesst sie wieder
  await zeigeAnsicht(seite, "#/quellen", "quellen", () => document.querySelectorAll("#quellen a").length > 0);
  alle.Quellen = { axe: await axeBeideSchemata(seite, "Quellen"), tab: (await tastaturRunde(seite, "Quellen")).befunde };
  await seite.focus("#quellen a");
  const quelleVerweis = await seite.evaluate(() => document.activeElement.id || document.activeElement.getAttribute("href"));
  await seite.keyboard.press("Enter");
  await seite.waitForFunction(() => !document.getElementById("quelle").hidden && document.activeElement?.id === "quelle-name", null, { timeout: 10000 });
  await seite.waitForTimeout(300);
  await seite.click("#inhalt-laden");
  await seite.waitForFunction(() => document.querySelectorAll("#inhalt li").length > 0, null, { timeout: 10000 });
  alle["Quelle (geoeffnet)"] = { axe: await axeBeideSchemata(seite, "Quelle"), tab: (await tastaturRunde(seite, "Quelle")).befunde };
  // Einlesen mit der Tastatur, nachdem eine Datei fehlt und eine Sidecar ohne Datei liegt; dann die Vorschau fuers
  // Aufraeumen (Enter, Fokus auf "Aufraeumen", Escape verwirft). Aufgeraeumt wird nicht.
  await t.test("Jetzt einlesen mit Enter: Fokus bleibt bedienbar, Ergebnis vorgelesen; Aufraeumen-Vorschau mit Escape verworfen", async () => {
    rmSync(join(quelle, "Zweite Probe (2002).ts"));
    // der Server schreibt hier keine Sidecars (keine Metadaten): eine Sidecar ohne ihre Datei
    writeFileSync(join(quelle, "Weg (2005).mkv.mediathek.json"), JSON.stringify({ datei: { art: "mkv", groesse: 2066053, pfade: ["Weg (2005).mkv"] } }));
    await seite.focus("#scannen-los");
    await seite.keyboard.press("Enter");
    const fokusBeimEinlesen = await seite.evaluate(() => document.activeElement?.id || document.activeElement?.tagName);
    await seite.waitForFunction(() => /Weg \(2005\)/.test(document.getElementById("verwaist").textContent), null, { timeout: 30000 })
      .catch(async () => assert.fail(`keine verwaiste Sidecar: ${JSON.stringify(await seite.evaluate(() => ({
        stand: document.getElementById("scannen-stand").textContent, verwaist: document.getElementById("verwaist").innerText,
        quelle: document.getElementById("quelle-stand").textContent, meldung: document.getElementById("meldung").textContent })))}; Ordner: ${readdirSync(quelle).join(", ")}`));
    await seite.waitForFunction(() => /Einlesen fertig/.test(document.getElementById("vorlesen").textContent), null, { timeout: 5000 });
    const fokusDanach = await seite.evaluate(() => document.activeElement?.id || document.activeElement?.tagName);
    assert.notEqual(fokusBeimEinlesen, "BODY", "Fokus faellt beim Einlesen an den Anfang der Seite");
    assert.notEqual(fokusDanach, "BODY", "Fokus nach dem Einlesen am Anfang der Seite");
    await seite.focus("#aufraeumen-vorschau");
    await seite.keyboard.press("Enter");
    await seite.waitForFunction(() => document.activeElement?.id === "aufraeumen-los", null, { timeout: 10000 });
    await seite.keyboard.press("Escape");
    await seite.waitForFunction(() => document.getElementById("aufraeumen-ergebnis").hidden && document.activeElement?.id === "aufraeumen-vorschau", null, { timeout: 5000 });
  });
  alle["Quelle (verwaiste Sidecar)"] = { axe: await axeBeideSchemata(seite, "Quelle verwaist"), tab: (await tastaturRunde(seite, "Quelle verwaist")).befunde };
  await t.test("Escape schliesst die Quelle, Fokus zurueck auf ihren Verweis", async () => {
    await seite.focus("#inhalt-filter");
    await seite.focus("#scannen-pfad");
    await seite.keyboard.press("Escape");
    await seite.waitForFunction(() => document.getElementById("quelle").hidden, null, { timeout: 5000 });
    // die Liste der Quellen laedt neu, dann steht der Fokus auf dem Verweis der geschlossenen Quelle
    await seite.waitForFunction((v) => (document.activeElement.id || document.activeElement.getAttribute("href")) === v, quelleVerweis, { timeout: 5000 })
      .catch(async () => assert.equal(await seite.evaluate(() => document.activeElement.id || document.activeElement.getAttribute("href")), quelleVerweis));
  });

  // Navigation: Enter auf "Auftraege" in den Bereichen fuehrt auf die Ueberschrift der Ansicht
  await t.test("Enter auf einem Bereich: Fokus auf dessen Ueberschrift", async () => {
    await seite.focus('#navigation a[href="#/auftraege"]');
    await seite.keyboard.press("Enter");
    await seite.waitForFunction(() => document.activeElement?.matches("#ansicht-auftraege h2"), null, { timeout: 5000 });
  });

  // Details mit Escape schliessen: Koppeln in einem frischen Kontext (ohne Token)
  const fremd = await browser.newContext({ locale: "de-DE", viewport: { width: 1280, height: 900 } });
  const koppeln = await fremd.newPage();
  koppeln.on("pageerror", (e) => konsole.push(e.message));
  await koppeln.goto(`${basis}/web/`);
  await koppeln.waitForFunction(() => window.referenzWeb?.zustand?.()?.ansicht === "koppeln", null, { timeout: 15000 });
  alle.Koppeln = { axe: await axeBeideSchemata(koppeln, "Koppeln"), tab: (await tastaturRunde(koppeln, "Koppeln")).befunde };
  await t.test("Escape schliesst aufgeklappte Details, Fokus auf ihrer Zusammenfassung", async () => {
    await koppeln.focus(".handtoken summary");
    await koppeln.keyboard.press("Enter");
    await koppeln.waitForFunction(() => document.querySelector(".handtoken").open, null, { timeout: 3000 });
    await koppeln.keyboard.press("Tab");
    await koppeln.keyboard.press("Escape");
    await koppeln.waitForFunction(() => !document.querySelector(".handtoken").open && document.activeElement?.matches(".handtoken summary"), null, { timeout: 3000 });
  });
  await fremd.close();

  // Englisch (Server-Sitzung 55, Liste 55 Punkt 4): dieselben Ansichten mit Sprache en aus dem Browser, angemeldet wie
  // oben (localStorage uebernommen); dann der Umschalter zurueck auf Deutsch, die Wahl bleibt ueber das Neuladen.
  const englisch = await browser.newContext({ locale: "en-GB", viewport: { width: 1280, height: 900 }, storageState: await kontext.storageState() });
  const en = await englisch.newPage();
  en.on("pageerror", (e) => konsole.push(e.message));
  await en.goto(`${basis}/web/`);
  await en.waitForFunction(() => window.referenzWeb?.zustand?.()?.ansicht, null, { timeout: 15000 });
  await t.test("Englisch: Sprache aus dem Browser, Seite und Bereiche auf Englisch", async () => {
    assert.equal(await en.evaluate(() => document.documentElement.lang), "en");
    assert.equal(await en.locator('#navigation a[href="#/auftraege"]').innerText(), "Jobs");
    assert.equal(await en.evaluate(() => window.referenzWeb.zustand().sprache.aktiv), "en");
  });
  for (const [hash, ansicht, name, bereit] of [
    ["#/", "liste", "Titelliste", () => document.querySelectorAll("#titelliste li button").length >= 1],
    ["#/pruefen", "pruefen", "Pruefen", () => document.getElementById("pruefen-stand").textContent.trim()],
    ["#/auftraege", "auftraege", "Auftraege", () => document.querySelectorAll("#uebersicht dt").length > 0],
    ["#/einstellungen", "einstellungen", "Einstellungen", () => document.querySelector("#form-einstellungen .herkunft").textContent.trim()],
    ["#/server", "server", "Server", () => document.querySelectorAll("#server-stand dt").length > 0],
    ["#/quellen", "quellen", "Quellen", () => document.querySelectorAll("#quellen a").length > 0],
    ["#/einrichtung", "einrichtung", "Einrichtung", () => document.querySelectorAll("#einrichtung-laufwerke li").length > 0],
    ["#/kopplung", "kopplung", "Kopplung", () => document.querySelectorAll("#kopplung-liste li").length > 0],
  ]) {
    await zeigeAnsicht(en, hash, ansicht, bereit, ansicht === "einrichtung" ? 90000 : 15000);
    alle[`${name} (en)`] = { axe: await axeBeideSchemata(en, `${name} en`), tab: (await tastaturRunde(en, `${name} en`)).befunde };
  }
  await zeigeAnsicht(en, "#/", "liste", () => document.querySelectorAll("#titelliste li button").length >= 1);
  await en.locator("#titelliste li button", { hasText: "Probe (2001)" }).first().focus();
  await en.keyboard.press("Enter");
  await en.waitForFunction(() => window.referenzWeb.zustand().ansicht === "titel" && document.getElementById("titel-name").textContent.trim(), null, { timeout: 10000 });
  await en.waitForTimeout(300);
  alle["Titel (en)"] = { axe: await axeBeideSchemata(en, "Titel en"), tab: (await tastaturRunde(en, "Titel en")).befunde };
  await t.test("Umschalter: Deutsch gewaehlt, vorgelesen, Fokus bleibt; nach dem Neuladen weiter Deutsch", async () => {
    await en.focus("#sprache");
    await en.selectOption("#sprache", "de");
    await en.waitForFunction(() => document.documentElement.lang === "de", null, { timeout: 5000 });
    await en.waitForFunction(() => /Sprache: Deutsch/.test(document.getElementById("vorlesen").textContent), null, { timeout: 3000 });
    assert.equal(await en.evaluate(() => document.activeElement?.id), "sprache");
    assert.equal(await en.locator('#navigation a[href="#/auftraege"]').innerText(), "Aufträge");
    await en.reload();
    await en.waitForFunction(() => window.referenzWeb?.zustand?.()?.ansicht, null, { timeout: 15000 });
    assert.equal(await en.evaluate(() => document.documentElement.lang), "de");
    assert.equal(await en.evaluate(() => window.referenzWeb.zustand().sprache.gewaehlt), "de");
  });
  await englisch.close();

  // Koppeln auf Englisch (frischer Kontext ohne Token)
  const fremdEn = await browser.newContext({ locale: "en-US", viewport: { width: 1280, height: 900 } });
  const koppelnEn = await fremdEn.newPage();
  koppelnEn.on("pageerror", (e) => konsole.push(e.message));
  await koppelnEn.goto(`${basis}/web/`);
  await koppelnEn.waitForFunction(() => window.referenzWeb?.zustand?.()?.ansicht === "koppeln", null, { timeout: 15000 });
  assert.equal(await koppelnEn.evaluate(() => document.documentElement.lang), "en");
  alle["Koppeln (en)"] = { axe: await axeBeideSchemata(koppelnEn, "Koppeln en"), tab: (await tastaturRunde(koppelnEn, "Koppeln en")).befunde };
  await fremdEn.close();
  await kontext.close();

  const befunde = Object.entries(alle).flatMap(([was, b]) => [...b.axe.map((z) => `${was}: ${z}`), ...b.tab.map((z) => `${was}: ${z}`)]);
  assert.deepEqual(befunde, [], `Befunde:\n${befunde.join("\n")}`);
  assert.deepEqual(konsole, [], "Fehler im Skript der Seite");
});

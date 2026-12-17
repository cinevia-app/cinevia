// Ablauftest im echten Browser, ohne WebDriver: bedient index.html im iframe (gleicher Ursprung) und
// meldet Zahlen an den Entwicklungsserver. Aufruf:
//   python3 werkzeuge/entwicklung.py --server ... --pin ... --pairing-log LOG --testbericht BERICHT
//   open -a Safari "http://127.0.0.1:8000/test/safari.html?titel=tit-235&direkt=https://192.168.178.148:48443"
// Der Kopplungscode kommt ueber GET /_test/code aus dem gespiegelten Server-Log.

const q = new URLSearchParams(location.search);
const TITEL = q.get("titel") || "tit-235";
const DIREKT = q.get("direkt");          // Server-Adresse fuer den Direktversuch (CORS, Zertifikat)
const SUCHE = q.get("suche") || "matrix";
const SPRUNG = Number(q.get("sprung") || 600);

const rahmen = document.getElementById("app");
const protokoll = document.getElementById("protokoll");
const pause = (ms) => new Promise((r) => setTimeout(r, ms));
const w = () => rahmen.contentWindow;
const d = () => rahmen.contentDocument;
const $ = (id) => d().getElementById(id);
const zustand = () => w().referenzWeb?.zustand?.() ?? null;

async function berichte(schritt, daten = {}) {
  const zeile = { zeit: new Date().toISOString(), schritt, ua: navigator.userAgent, ...daten };
  protokoll.textContent += `${schritt}: ${JSON.stringify(daten).slice(0, 300)}\n`;
  try {
    await fetch("/_test/bericht", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(zeile) });
  } catch { /* nur Anzeige */ }
}

async function warte(bedingung, ms = 15000, takt = 250) {
  const ende = Date.now() + ms;
  while (Date.now() < ende) {
    try { const r = bedingung(); if (r) return r; } catch { /* Rahmen laedt */ }
    await pause(takt);
  }
  return null;
}

async function ladeApp() {
  rahmen.src = "../index.html";
  await new Promise((r) => rahmen.addEventListener("load", r, { once: true }));
  return warte(() => zustand());
}

function fehlerBild(e) { return { name: e?.name, text: String(e?.message || e) }; }

async function direktVersuch() {
  if (!DIREKT) return;
  const r = {};
  try {
    const a = await fetch(`${DIREKT}/api/v1/server`, { mode: "cors" });
    r.server = { status: a.status, acao: a.headers.get("access-control-allow-origin") };
  } catch (e) { r.server = { fehler: fehlerBild(e) }; }
  try {
    const a = await fetch(`${DIREKT}/api/v1/titel?limit=1`, { headers: { Authorization: "Bearer ungueltig" } });
    r.titelMitKopf = { status: a.status };
  } catch (e) { r.titelMitKopf = { fehler: fehlerBild(e) }; }
  // Ein Bild laedt ohne CORS; scheitert es, liegt es am Zertifikat oder an der Adresse.
  r.bild = await new Promise((fertig) => {
    const i = new Image();
    const t = setTimeout(() => fertig("zeitueberschreitung"), 8000);
    i.onload = () => { clearTimeout(t); fertig("geladen"); };
    i.onerror = () => { clearTimeout(t); fertig("fehler"); };
    i.src = `${DIREKT}/api/v1/server?bild=${Date.now()}`;
  });
  await berichte("direkt", r);
}

async function direktVideo(url) {
  // Dieselbe HLS-Adresse (mit zugang) direkt vom Server statt ueber den Proxy.
  if (!DIREKT || !url) return;
  const v = document.createElement("video");
  v.muted = true;
  v.src = DIREKT + url;
  document.body.append(v);
  v.play().catch(() => {});
  await warte(() => v.readyState >= 2 || v.error, 15000);
  await berichte("direkt-video", { readyState: v.readyState, fehler: v.error ? { code: v.error.code, text: v.error.message } : null, currentTime: v.currentTime });
  v.removeAttribute("src");
  v.load();
  v.remove();
}

/** Escape im Rahmen druecken (auf dem Element mit Fokus, wie die Taste). */
function escape() {
  const ziel = d().activeElement || d().body;
  ziel.dispatchEvent(new (w().KeyboardEvent)("keydown", { key: "Escape", bubbles: true, cancelable: true }));
}

async function tastaturRunde() {
  for (const [hash, ansicht] of [["#/auftraege", "auftraege"], ["#/einstellungen", "einstellungen"], ["#/quellen", "quellen"],
    ["#/server", "server"], ["#/einrichtung", "einrichtung"], ["#/", "liste"]]) {
    w().location.hash = hash;
    await warte(() => zustand()?.ansicht === ansicht);
    await pause(800);
    const z = w().referenzWeb.zugaenglichkeit();
    await berichte("tastatur", { ansicht, fokus: z.fokus, fokusText: z.fokusText, bedienbar: z.bedienbar, ohneName: z.ohneName,
      positiverTabindex: z.positiverTabindex, ok: z.fokusInAnsicht && /^h2/.test(z.fokus || "") && !z.ohneName.length && !z.positiverTabindex });
  }
  // Quelle oeffnen: Fokus auf ihren Namen; Escape: zu, Fokus zurueck auf ihren Verweis
  w().location.hash = "#/quellen";
  const verweis = await warte(() => d().querySelector("#quellen a[href^='#/quellen/']"));
  if (!verweis) return berichte("tastatur-escape", { ok: false, grund: "keine Quelle" });
  w().location.hash = verweis.getAttribute("href");
  await warte(() => !$("quelle").hidden && zustand()?.quelle);
  await pause(500);
  const offen = w().referenzWeb.zugaenglichkeit();
  escape();
  const zu = await warte(() => $("quelle").hidden && d().activeElement?.tagName === "A" && d().activeElement);
  await berichte("tastatur-escape", { offenFokus: offen.fokus, ohneName: offen.ohneName, zuFokus: zu?.getAttribute("href") ?? null,
    ok: offen.fokus === "h3#quelle-name" && !offen.ohneName.length && zu?.getAttribute("href") === verweis.getAttribute("href") });
  // Escape ohne offenes: nichts passiert (Ansicht bleibt)
  escape();
  await pause(300);
  await berichte("tastatur-escape-leer", { ansicht: zustand()?.ansicht, ok: zustand()?.ansicht === "quellen" });
  w().location.hash = "#/";
  await warte(() => zustand()?.ansicht === "liste");
}

async function ablauf() {
  await berichte("start", { titel: TITEL, direkt: DIREKT, hls: document.createElement("video").canPlayType("application/vnd.apple.mpegurl") });
  await direktVersuch();

  // 1. Verbinden (gleicher Ursprung: Adresse leer)
  // Token eines abgebrochenen Vorlaufs erst widerrufen (K5), dann vergessen.
  const alt = JSON.parse(localStorage.getItem("referenz-web.verbindung") || "null");
  if (alt?.tokenId) {
    const r = await fetch(`/api/v1/tokens/${encodeURIComponent(alt.tokenId)}`, { method: "DELETE", headers: { Authorization: `Bearer ${alt.token}` } }).catch(() => null);
    await berichte("vorlauf-entkoppelt", { tokenId: alt.tokenId, status: r?.status ?? null });
  }
  localStorage.removeItem("referenz-web.verbindung");
  await ladeApp();
  $("adresse").value = "";
  $("form-verbinden").requestSubmit();
  const k = await warte(() => zustand()?.ansicht === "koppeln" && zustand());
  await berichte("verbunden", { ansicht: k?.ansicht, server: k?.server, meldung: k?.meldung });
  if (!k) return berichte("abbruch", { grund: "keine Kopplungsansicht", zustand: zustand() });

  // 2. Koppeln per Code
  $("geraetename").value = "Referenz-Web (Ablauftest)";
  $("form-anfragen").requestSubmit();
  const p = await warte(() => zustand()?.pairing?.id && zustand().pairing);
  if (!p) return berichte("abbruch", { grund: "keine Kopplung", zustand: zustand() });
  let code = null;
  for (const ende = Date.now() + 30000; !code && Date.now() < ende; await pause(500)) {
    const r = await fetch(`/_test/code?id=${encodeURIComponent(p.id)}`);
    if (r.ok) code = (await r.json()).code;
  }
  await berichte("kopplung", { pairing: p.id, codeGefunden: !!code });
  if (!code) return berichte("abbruch", { grund: "Code nicht im Log" });
  $("code").value = code;
  $("form-bestaetigen").requestSubmit();
  const l = await warte(() => zustand()?.ansicht === "liste" && zustand().liste.anzahl > 0 && zustand());
  await berichte("gekoppelt", { gekoppelt: l?.gekoppelt, liste: l?.liste, browser: l?.browser, meldung: l?.meldung });
  if (!l) return berichte("abbruch", { zustand: zustand() });

  // 2b. Ohne Maus (Server-Sitzung 43): jede Ansicht der Verwaltung; der Fokus muss auf ihrer Ueberschrift stehen,
  // jedes bedienbare Element einen Namen haben, kein positiver tabindex; Escape schliesst die Quelle
  await tastaturRunde();

  // 3. Liste: Cursor und Suche
  if (l.liste.weiter) {
    const vorher = l.liste.anzahl;
    $("mehr").click();
    const n = await warte(() => zustand().liste.anzahl > vorher && zustand().liste);
    await berichte("weitere", { vorher, nachher: n?.anzahl, gesamt: n?.gesamt, weiter: n?.weiter });
  }
  $("suche").value = SUCHE;
  $("suche").dispatchEvent(new Event("input", { bubbles: true }));
  const s = await warte(() => zustand().liste.suche === SUCHE && zustand().liste);
  await pause(800);
  const erste = Array.from(d().querySelectorAll("#titelliste .name")).slice(0, 3).map((x) => x.textContent);
  await berichte("suche", { suche: SUCHE, anzahl: zustand().liste.anzahl, gesamt: zustand().liste.gesamt, erste, ok: !!s });

  // 4. Titel
  w().location.hash = `#/titel/${encodeURIComponent(TITEL)}`;
  const t = await warte(() => zustand()?.ansicht === "titel" && d().querySelectorAll("#fassungen tbody tr").length > 0 && zustand());
  await berichte("titel", { titel: t?.titel, fassungen: d().querySelectorAll("#fassungen tbody tr").length,
    kopf: d().getElementById("titel-name").textContent, zeile: d().getElementById("titel-zeile").textContent, meldung: t?.meldung });

  // 5. Aushandeln und Wiedergabe
  $("video").muted = true;
  $("abspielen").click();
  const a = await warte(() => zustand().angebote !== null && zustand(), 20000);
  await berichte("aushandeln", { angebot: a?.angebot, angebote: a?.angebote, text: d().getElementById("angebot").textContent.slice(0, 600) });
  if (!a?.angebot) return berichte("abbruch", { grund: "kein spielbares Angebot", zustand: zustand() });
  const spielt = await warte(() => { const v = zustand().video; return v.readyState >= 3 && v.currentTime > 2 && zustand(); }, 60000, 500);
  await berichte("wiedergabe", { video: (spielt || zustand()).video, kapitel: zustand().kapitel,
    kapitelHinweis: d().getElementById("kapitel-hinweis").textContent, tonAuswahl: d().getElementById("tonspur").options.length });

  // 6. Tonspur wechseln (W8), wenn es mehrere gibt
  const ton = zustand().video.ton || [];
  if (ton.length > 1) {
    const ziel = ton.findIndex((x) => !x.enabled);
    $("tonspur").value = String(ziel);
    $("tonspur").dispatchEvent(new Event("change", { bubbles: true }));
    const t0 = zustand().video.currentTime;
    await pause(4000);
    const nach = zustand().video;
    await berichte("tonspur", { ziel, ton: nach.ton, vorher: t0, nachher: nach.currentTime, fehler: nach.fehler });
  }

  // 6b. Bilduntertitel vom Server (W6): automatische Wahl, jede Bildspur einmal, Lage als Zahlen
  const bt = await warte(() => zustand().bildtitel.datei_id && zustand().bildtitel, 15000);
  await berichte("bildtitel-auto", { spuren: bt?.spuren, spur: bt?.spur, auto: bt?.auto, stand: bt?.stand,
    optionen: Array.from(d().getElementById("untertitel").options).map((o) => o.value) });
  for (const spur of bt?.spuren || []) {
    $("untertitel").value = `b:${spur}`;
    $("untertitel").dispatchEvent(new Event("change", { bubbles: true }));
    const bereit = await warte(() => zustand().bildtitel.spur === spur && ["bereit", "fehler"].includes(zustand().bildtitel.stand) && zustand().bildtitel, 120000, 500);
    if (!bereit || bereit.stand !== "bereit") {
      await berichte("bildtitel", { spur, ok: false, stand: bereit?.stand, text: d().getElementById("bildtitel-stand").textContent });
      continue;
    }
    $("video").pause();
    $("video").currentTime = bereit.erster + 0.3;
    const sicht = await warte(() => zustand().bildtitel.sichtbar.length > 0 && zustand(), 15000, 250);
    const b = (sicht || zustand()).bildtitel;
    const innen = b.sichtbar.every((r) => r.x >= 0 && r.y >= 0 && r.x + r.breite <= b.ebene.breite + 1 && r.y + r.hoehe <= b.ebene.hoehe + 1);
    await berichte("bildtitel", { spur, ok: !!sicht && innen, eintraege: b.eintraege, aufloesung: b.aufloesung, erster: b.erster,
      zeit: zustand().video.currentTime, sichtbar: b.sichtbar, ebene: b.ebene, video: [zustand().video.videoWidth, zustand().video.videoHeight],
      angefragt: b.angefragt, im_flug: b.im_flug });
  }
  if (bt?.spuren?.length) {
    $("untertitel").value = "";
    $("untertitel").dispatchEvent(new Event("change", { bubbles: true }));
    await pause(500);
    await berichte("bildtitel-aus", { spur: zustand().bildtitel.spur, sichtbar: zustand().bildtitel.sichtbar.length,
      kinder: d().getElementById("bildtitel").children.length });
    $("video").play().catch(() => {});
  }

  // 6c. Untertitel-Gruppe im HLS (Server-Sitzung 40): Vorgabe, jede Textspur einmal zeigen, dann aus und gemerkt
  const gruppe = await warte(() => (zustand().video.text || []).some((t) => ["subtitles", "captions", "forced"].includes(t.kind)) && zustand(), 10000);
  const sel = d().getElementById("untertitel");
  await berichte("textspuren-vorgabe", { text: (gruppe || zustand()).video.text, textwahl: zustand().textwahl,
    optionen: Array.from(sel.options).map((o) => [o.value, o.textContent]), gemerkt: localStorage.getItem("referenz-web.untertitel") });
  for (const o of Array.from(sel.options).filter((x) => /^\d+$/.test(x.value))) {
    sel.value = o.value;
    sel.dispatchEvent(new Event("change", { bubbles: true }));
    await pause(300);
    const text = zustand().video.text;
    await berichte("textspur", { wert: o.value, name: o.textContent, zeigt: text.filter((t) => t.mode === "showing").map((t) => t.label),
      ok: text[Number(o.value)]?.mode === "showing" && text.filter((t) => t.mode === "showing").length === 1, gemerkt: localStorage.getItem("referenz-web.untertitel") });
  }
  if (Array.from(sel.options).some((x) => /^\d+$/.test(x.value))) {
    sel.value = "";
    sel.dispatchEvent(new Event("change", { bubbles: true }));
    await pause(300);
    await berichte("textspur-aus", { zeigt: zustand().video.text.filter((t) => t.mode === "showing").length, textwahl: zustand().textwahl,
      gemerkt: localStorage.getItem("referenz-web.untertitel") });
  }

  // 7. Sprung und Pause, Fortschritt
  $("video").currentTime = SPRUNG;
  const g = await warte(() => { const v = zustand().video; return Math.abs(v.currentTime - SPRUNG) < 30 && v.readyState >= 3 && zustand(); }, 30000, 500);
  await pause(2500);
  $("video").pause();
  await pause(2000);
  await berichte("sprung", { soll: SPRUNG, ist: zustand().video.currentTime, ok: !!g, fortschritt: zustand().fortschritt,
    anzeige: d().getElementById("fortschritt-stand").textContent });

  // Direkt vom Server statt ueber den Proxy (Zertifikat), mit der Zugangs-URL dieses Angebots
  await direktVideo(w().document.getElementById("video").getAttribute("src"));

  // 8. Neu laden: Token aus localStorage, Fortsetzen-Hinweis
  // Neue Abfrage erzwingt ein echtes Neuladen (nur der #-Teil waere eine Navigation ohne load).
  rahmen.src = `../index.html?neu=${Date.now()}#/titel/${encodeURIComponent(TITEL)}`;
  await new Promise((r) => rahmen.addEventListener("load", r, { once: true }));
  const n = await warte(() => zustand()?.ansicht === "titel" && /Fortsetzen/.test(d().getElementById("fortsetzen-hinweis").textContent) && zustand(), 15000);
  await berichte("neu-geladen", { ansicht: zustand()?.ansicht, gekoppelt: zustand()?.gekoppelt, hinweis: d().getElementById("fortsetzen-hinweis").textContent, ok: !!n });

  // 9. Aufraeumen: Fortschritt dieses Tests loeschen, dann entkoppeln (K5)
  try {
    const gespeichert = JSON.parse(localStorage.getItem("referenz-web.verbindung") || "null");
    const r = await fetch(`/api/v1/fortschritt/${encodeURIComponent(TITEL)}`, { method: "DELETE", headers: { Authorization: `Bearer ${gespeichert?.token}` } });
    await berichte("fortschritt-geloescht", { status: r.status });
  } catch (e) { await berichte("fortschritt-geloescht", { fehler: fehlerBild(e) }); }
  $("entkoppeln").click();
  const e = await warte(() => zustand()?.ansicht === "koppeln" && !zustand().gekoppelt && zustand());
  await berichte("entkoppelt", { ok: !!e, gespeichert: localStorage.getItem("referenz-web.verbindung") !== null });
  await berichte("ende", {});
}

ablauf()
  .catch((e) => berichte("ausnahme", { fehler: fehlerBild(e), stack: String(e?.stack || "").slice(0, 500) }))
  .finally(async () => {
    // Nach einem Abbruch nicht gekoppelt zurueckbleiben (K5).
    if (zustand()?.gekoppelt) {
      $("entkoppeln").click();
      const e = await warte(() => !zustand().gekoppelt);
      await berichte("aufgeraeumt", { entkoppelt: !!e });
    }
  });

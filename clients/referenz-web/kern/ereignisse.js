// Ereignisstrom (`GET /ereignisse`, SSE) ohne DOM. Der Browser-eigene EventSource kann keinen
// Authorization-Kopf setzen; darum fetch mit lesbarem Strom und ein eigener Leser fuer `id:`, `event:`, `data:`.
// Bisher nur fuer die Neustart-Ankuendigung (Server-Sitzung 42, Erweiterung `neustart_ankuendigung`):
// `server.neustart_angekuendigt` mit `{sekunden, um, grund, version?}` und `server.neustart_abgesagt`.

import { t as tx } from "./sprache.js";

/** Zerlegt einen SSE-Strom, der in beliebigen Stuecken ankommt, in Ereignisse `{id, typ, daten}`.
 * `daten` ist das JSON aus `data:` (Schema `Ereignis`), sonst der Text. Kommentare (`: lebt`) entfallen. */
export class SseLeser {
  constructor() { this.rest = ""; }

  /** @param {string} stueck @returns {Array<{id: string|null, typ: string, daten: any}>} */
  fuettern(stueck) {
    this.rest += stueck.replace(/\r\n/g, "\n");
    const aus = [];
    let ende;
    while ((ende = this.rest.indexOf("\n\n")) >= 0) {
      const block = this.rest.slice(0, ende);
      this.rest = this.rest.slice(ende + 2);
      let id = null, typ = "message";
      const daten = [];
      for (const zeile of block.split("\n")) {
        if (!zeile || zeile.startsWith(":")) continue;
        const i = zeile.indexOf(":");
        const feld = i < 0 ? zeile : zeile.slice(0, i);
        const wert = i < 0 ? "" : zeile.slice(i + 1).replace(/^ /, "");
        if (feld === "id") id = wert;
        else if (feld === "event") typ = wert;
        else if (feld === "data") daten.push(wert);
      }
      if (daten.length === 0) continue;
      const text = daten.join("\n");
      let wert = text;
      try { wert = JSON.parse(text); } catch { /* kein JSON: Text lassen */ }
      aus.push({ id, typ, daten: wert });
    }
    return aus;
  }
}

/**
 * Stand der Neustart-Ankuendigung aus den Ereignissen. `um` (absolut) geht vor `sekunden`, damit ein verspaetet
 * gelesenes oder nachgeholtes Ereignis nicht von vorn zaehlt.
 */
export class NeustartStand {
  constructor() { this.um = null; this.grund = null; this.version = null; }

  /** Ein Ereignis aus dem Strom; liefert true, wenn sich der Stand geaendert hat. */
  ereignis(e, jetzt = new Date()) {
    if (e.typ === "server.neustart_abgesagt") {
      const war = this.um !== null;
      this.um = null;
      return war;
    }
    if (e.typ !== "server.neustart_angekuendigt") return false;
    const d = e.daten?.daten || {};
    let um = d.um ? new Date(d.um) : null;
    if (!um || Number.isNaN(um.getTime())) {
      if (!Number.isFinite(d.sekunden)) return false;
      const ab = e.daten?.zeit ? new Date(e.daten.zeit) : jetzt;
      um = new Date((Number.isNaN(ab.getTime()) ? jetzt : ab).getTime() + d.sekunden * 1000);
    }
    this.um = um;
    this.grund = d.grund || null;
    this.version = d.version || null;
    return true;
  }

  /** Der Server ist wieder da (Strom nach dem Neustart neu geoeffnet, ohne neue Ankuendigung). */
  wiederDa() {
    const war = this.um !== null;
    this.um = null;
    return war;
  }

  /** Sekunden bis zum Neustart (0, wenn die Zeit um ist); `null` ohne Ankuendigung. */
  rest(jetzt = new Date()) {
    return this.um === null ? null : Math.max(0, Math.ceil((this.um.getTime() - jetzt.getTime()) / 1000));
  }

  /** Text fuer den Hinweis, `null` ohne Ankuendigung. */
  text(jetzt = new Date()) {
    const s = this.rest(jetzt);
    if (s === null) return null;
    const wozu = this.grund === "aktualisierung" ? (this.version ? tx("er.aktualisierung_auf", { version: this.version }) : tx("er.aktualisierung")) : "";
    return s > 0
      ? tx("er.neustart_in", { s, wozu })
      : tx("er.neustart", { wozu });
  }
}

/**
 * Haelt einen Ereignisstrom offen und ruft `beiEreignis({id, typ, daten})` je Ereignis. Verbindet sich nach einem
 * Abbruch neu (1 s, dann bis 15 s), mit `Last-Event-ID`. `beiVerbunden(n)` nach jedem Oeffnen (n = 1 beim ersten).
 * Endet mit `signal` oder bei 401/403 (Token weg). Ohne lesbaren Strom (alte Browser) endet es still.
 */
export async function folgeEreignisse(v, { typen = [], beiEreignis, beiVerbunden, signal, warte = (ms) => new Promise((r) => setTimeout(r, ms)) } = {}) {
  let letzte = null, pause = 1000, n = 0;
  while (!signal?.aborted) {
    try {
      const kopf = { Accept: "text/event-stream" };
      if (v.token) kopf.Authorization = `Bearer ${v.token}`;
      if (letzte) kopf["Last-Event-ID"] = letzte;
      const antwort = await v.fetch(v.url("/ereignisse", typen.length ? { typen: typen.join(",") } : undefined), { headers: kopf, signal, cache: "no-store" });
      if (antwort.status === 401 || antwort.status === 403) return;
      if (!antwort.ok || !antwort.body?.getReader) throw new Error(`HTTP ${antwort.status}`);
      n += 1;
      pause = 1000;
      beiVerbunden?.(n);
      const leser = new SseLeser(), strom = antwort.body.getReader(), text = new TextDecoder();
      for (;;) {
        const { done, value } = await strom.read();
        if (done) break;
        for (const e of leser.fuettern(text.decode(value, { stream: true }))) {
          if (e.id) letzte = e.id;
          beiEreignis?.(e);
        }
      }
    } catch (e) {
      if (signal?.aborted || e?.name === "AbortError") return;
    }
    if (signal?.aborted) return;
    await warte(pause);
    pause = Math.min(15000, pause * 2);
  }
}

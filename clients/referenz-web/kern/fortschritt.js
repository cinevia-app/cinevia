// Fortschritt melden: alle `takt` Sekunden waehrend der Wiedergabe und bei Pause, Sprung, Ende,
// Verlassen der Seite. G8: hoechstens eine Meldung je Sekunde.

import { fortschrittSetzen } from "./katalog.js";

export class FortschrittMelder {
  /**
   * @param {object} o
   * @param {import("./verbindung.js").Verbindung} o.verbindung
   * @param {string} o.titelId
   * @param {string} [o.dateiId]
   * @param {() => {position: number, dauer: number}} o.stand  liest den Player
   * @param {number} [o.takt] Sekunden
   * @param {(e: object) => void} [o.beiMeldung] Rueckmeldung fuer Anzeige und Tests
   */
  constructor({ verbindung, titelId, dateiId, stand, takt = 10, beiMeldung = () => {}, uhr = () => Date.now() }) {
    Object.assign(this, { verbindung, titelId, dateiId, stand, takt, beiMeldung, uhr });
    this.letzte = 0;
    this.letztePosition = null;
    this.zeitgeber = null;
    this.laeuft = false;
    this.meldungen = 0;
    this.fehler = null;
  }

  start() {
    if (this.zeitgeber) return;
    this.zeitgeber = setInterval(() => { if (this.laeuft) this.melde("takt"); }, this.takt * 1000);
  }

  stop() {
    clearInterval(this.zeitgeber);
    this.zeitgeber = null;
  }

  /** @param {string} grund takt, pause, sprung, ende, verlassen */
  async melde(grund, { erzwingen = false } = {}) {
    const jetzt = this.uhr();
    if (!erzwingen && jetzt - this.letzte < 1000) return null;
    const { position, dauer } = this.stand();
    if (!Number.isFinite(position)) return null;
    if (!erzwingen && grund === "takt" && this.letztePosition !== null && Math.abs(position - this.letztePosition) < 1) return null;
    this.letzte = jetzt;
    this.letztePosition = position;
    try {
      const r = await fortschrittSetzen(this.verbindung, this.titelId, {
        position, dauer, dateiId: this.dateiId, zeit: new Date(jetzt),
      });
      this.meldungen += 1;
      this.fehler = null;
      this.beiMeldung({ grund, position, ...r });
      return r;
    } catch (e) {
      this.fehler = e;
      this.beiMeldung({ grund, position, fehler: e });
      return null;
    }
  }
}

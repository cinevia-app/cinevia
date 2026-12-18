// Report progress: every `tick` seconds during playback and on pause, seek, end and leaving the
// page. G8: at most one report per second.

import { setProgress } from "./catalog.js";

export class ProgressReporter {
  /**
   * @param {object} o
   * @param {import("./connection.js").Connection} o.connection
   * @param {string} o.titleId
   * @param {string} [o.fileId]
   * @param {() => {position: number, duration: number}} o.snapshot  reads the player
   * @param {number} [o.tick] seconds
   * @param {(e: object) => void} [o.onMessage] feedback for display and tests
   */
  constructor({ connection, titleId, fileId, snapshot, tick = 10, onMessage = () => {}, clock = () => Date.now() }) {
    Object.assign(this, { connection, titleId, fileId, snapshot, tick, onMessage, clock });
    this.last = 0;
    this.lastPosition = null;
    this.timer = null;
    this.running = false;
    this.messages = 0;
    this.error = null;
  }

  start() {
    if (this.timer) return;
    this.timer = setInterval(() => { if (this.running) this.report("tick"); }, this.tick * 1000);
  }

  stop() {
    clearInterval(this.timer);
    this.timer = null;
  }

  /** @param {string} reason tick, pause, seek, end, leave */
  async report(reason, { force = false } = {}) {
    const now = this.clock();
    if (!force && now - this.last < 1000) return null;
    const { position, duration } = this.snapshot();
    if (!Number.isFinite(position)) return null;
    if (!force && reason === "tick" && this.lastPosition !== null && Math.abs(position - this.lastPosition) < 1) return null;
    this.last = now;
    this.lastPosition = position;
    try {
      const r = await setProgress(this.connection, this.titleId, {
        position, duration, fileId: this.fileId, time: new Date(now),
      });
      this.messages += 1;
      this.error = null;
      this.onMessage({ reason, position, ...r });
      return r;
    } catch (e) {
      this.error = e;
      this.onMessage({ reason, position, error: e });
      return null;
    }
  }
}

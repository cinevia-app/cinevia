// Event stream (`GET /events`, SSE) without DOM. The browser's own EventSource cannot set an Authorization
// header; therefore fetch with a readable stream and a reader of our own for `id:`, `event:`, `data:`.
// So far only for the restart announcement (server session 42, extension `restart_announcement`):
// `server.restart_announced` with `{seconds, scheduled_at, reason, version?}` and `server.restart_canceled`.

import { t as tx } from "./language.js";

/** Splits an SSE stream that arrives in arbitrary pieces into events `{id, type, data}`.
 * `data` is the JSON from `data:` (schema `Event`), otherwise the text. Comments (`: alive`) are dropped. */
export class SseReader {
  constructor() { this.rest = ""; }

  /** @param {string} piece @returns {Array<{id: string|null, type: string, data: any}>} */
  feed(piece) {
    this.rest += piece.replace(/\r\n/g, "\n");
    const events = [];
    let end;
    while ((end = this.rest.indexOf("\n\n")) >= 0) {
      const block = this.rest.slice(0, end);
      this.rest = this.rest.slice(end + 2);
      let id = null, type = "message";
      const data = [];
      for (const line of block.split("\n")) {
        if (!line || line.startsWith(":")) continue;
        const i = line.indexOf(":");
        const field = i < 0 ? line : line.slice(0, i);
        const fieldValue = i < 0 ? "" : line.slice(i + 1).replace(/^ /, "");
        if (field === "id") id = fieldValue;
        else if (field === "event") type = fieldValue;
        else if (field === "data") data.push(fieldValue);
      }
      if (data.length === 0) continue;
      const text = data.join("\n");
      let payload = text;
      try { payload = JSON.parse(text); } catch { /* not JSON: keep the text */ }
      events.push({ id, type, data: payload });
    }
    return events;
  }
}

/**
 * State of the restart announcement from the events. `scheduled_at` (absolute) wins over `seconds`, so an event
 * read late or replayed does not count from the start again.
 */
export class RestartState {
  constructor() { this.scheduled_at = null; this.reason = null; this.version = null; }

  /** An event from the stream; returns true if the state changed. */
  event(e, now = new Date()) {
    if (e.type === "server.restart_canceled") {
      const was = this.scheduled_at !== null;
      this.scheduled_at = null;
      return was;
    }
    if (e.type !== "server.restart_announced") return false;
    const d = e.data?.data || {};
    let scheduled_at = d.scheduled_at ? new Date(d.scheduled_at) : null;
    if (!scheduled_at || Number.isNaN(scheduled_at.getTime())) {
      if (!Number.isFinite(d.seconds)) return false;
      const sent = e.data?.time ? new Date(e.data.time) : now;
      scheduled_at = new Date((Number.isNaN(sent.getTime()) ? now : sent).getTime() + d.seconds * 1000);
    }
    this.scheduled_at = scheduled_at;
    this.reason = d.reason || null;
    this.version = d.version || null;
    return true;
  }

  /** The server is back (stream reopened after the restart, without a new announcement). */
  againPresent() {
    const was = this.scheduled_at !== null;
    this.scheduled_at = null;
    return was;
  }

  /** Seconds until the restart (0 when the time is up); `null` without an announcement. */
  rest(now = new Date()) {
    return this.scheduled_at === null ? null : Math.max(0, Math.ceil((this.scheduled_at.getTime() - now.getTime()) / 1000));
  }

  /** Text for the hint, `null` without an announcement. */
  text(now = new Date()) {
    const s = this.rest(now);
    if (s === null) return null;
    const purpose = this.reason === "update" ? (this.version ? tx("events.update_on", { version: this.version }) : tx("events.update")) : "";
    return s > 0
      ? tx("events.restart_in", { s, purpose })
      : tx("events.restart", { purpose });
  }
}

/**
 * Keeps an event stream open and calls `onEvent({id, type, data})` per event. Reconnects after a break
 * (1 s, then up to 15 s), with `Last-Event-ID`. `onConnected(n)` after every opening (n = 1 for the first).
 * Ends with `signal` or on 401/403 (token gone). Without a readable stream (old browsers) it ends silently.
 */
export async function followEvents(v, { types = [], onEvent, onConnected, signal, waitFor = (ms) => new Promise((r) => setTimeout(r, ms)) } = {}) {
  let last = null, pause = 1000, n = 0;
  while (!signal?.aborted) {
    try {
      const header = { Accept: "text/event-stream" };
      if (v.token) header.Authorization = `Bearer ${v.token}`;
      if (last) header["Last-Event-ID"] = last;
      const response = await v.fetch(v.url("/events", types.length ? { types: types.join(",") } : undefined), { headers: header, signal, cache: "no-store" });
      if (response.status === 401 || response.status === 403) return;
      if (!response.ok || !response.body?.getReader) throw new Error(`HTTP ${response.status}`);
      n += 1;
      pause = 1000;
      onConnected?.(n);
      const reader = new SseReader(), stream = response.body.getReader(), decoder = new TextDecoder();
      for (;;) {
        const { done, value } = await stream.read();
        if (done) break;
        for (const e of reader.feed(decoder.decode(value, { stream: true }))) {
          if (e.id) last = e.id;
          onEvent?.(e);
        }
      }
    } catch (e) {
      if (signal?.aborted || e?.name === "AbortError") return;
    }
    if (signal?.aborted) return;
    await waitFor(pause);
    pause = Math.min(15000, pause * 2);
  }
}

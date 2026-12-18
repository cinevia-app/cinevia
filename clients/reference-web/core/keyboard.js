// Use without a mouse and with a screen reader (server session 43, brief 37 item 3; docs/operations.md, use
// without a mouse). No DOM: what Escape closes, where the focus goes after a change of view, what is read aloud and
// how often, and unique names for buttons that would otherwise have the same name in every row. app.js applies it.

import { t as tx } from "./language.js";

/**
 * What Escape closes, from the inside out. `placement` describes what is open right now and where the focus is:
 * - `field`: the focus is in the search field or a select (Escape belongs to the field)
 * - `details`: the focus is in an open `<details>` (such as "Enter a token by hand")
 * - `preview`: a preview waits for its confirmation ("enqueue" or "cleanup"); Escape discards it
 * - `source`: the single view of a source is open (its id)
 * Returns `{ close, focus }` (`focus`: where the focus goes afterwards) or null: then Escape does nothing, and
 * the browser keeps its own meaning (leave full screen, clear the search, close a select).
 * The browser closes native dialogs (`confirm`, `prompt` for the PIN) itself with Escape.
 */
export function escapeTarget(placement = {}) {
  if (placement.field) return null;   // in the search field and in selects Escape belongs to the field (clear, collapse)
  if (placement.details) return { close: "details", focus: "summary" };
  if (placement.preview === "enqueue") return { close: "enqueue-result", focus: "enqueue-preview" };
  if (placement.preview === "cleanup") return { close: "cleanup-result", focus: "cleanup-preview" };
  if (placement.source) return { close: "source", focus: placement.source };
  return null;
}

/** Heading the focus jumps to after a change of view (VoiceOver reads it aloud). */
export function focusTarget(view) {
  return view ? `view-${view}` : null;
}

/** Should the focus jump? Only when the view changes, not on every redraw of the same view. */
export function focusChange(before, now) {
  return !!now && before !== now;
}

/**
 * Reading aloud through a live region (`aria-live`), with two rules:
 * - the same text within `equalSeconds` only once (redraw, double click);
 * - running states (scan, update) per `key` at most every `intervalSeconds`, unless the state changes (`state`,
 *   e.g. "running" to "done"): otherwise VoiceOver reads the same line every second.
 * `say` and `snapshot` return the text to read aloud, or null.
 */
export class Announcer {
  constructor({ equalSeconds = 2, intervalSeconds = 15 } = {}) {
    this.equalSeconds = equalSeconds;
    this.intervalSeconds = intervalSeconds;
    this.last = null;
    this.statuses = new Map();
  }

  say(text, now = Date.now() / 1000) {
    const t = String(text ?? "").trim();
    if (!t) return null;
    if (this.last && this.last.text === t && now - this.last.time < this.equalSeconds) return null;
    this.last = { text: t, time: now };
    return t;
  }

  snapshot(key, state, text, now = Date.now() / 1000) {
    const old = this.statuses.get(key);
    if (old && old.state === state && now - old.time < this.intervalSeconds) return null;
    if (old && old.state === state && old.text === text) return null;
    this.statuses.set(key, { state, text, time: now });
    return this.say(text, now);
  }

  forget(key) { this.statuses.delete(key); }
}

/**
 * Reading the restart announcement aloud: the visible line counts down every second; it is read aloud only when it
 * appears, at 10 s left and when it disappears ("canceled" or "back again"). `before`/`now`: seconds left
 * (null = no notice). Returns the text or null.
 */
export function restartAnnouncement(before, now, text) {
  if (now == null) return before != null ? tx("kbd.again_reachable") : null;
  if (before == null) return text;
  if (before > 10 && now <= 10 && now > 0) return text;
  return null;
}

/** Pairings that are new since the last query (one announcement each with device and code). */
export function newPairings(known, list) {
  const old = new Set(known || []);
  return (list || []).filter((k) => k && k.id != null && !old.has(k.id));
}

/** Code for reading aloud in groups of three: "123 456" instead of "one hundred twenty-three thousand ...". */
export function codeSpoken(code) {
  const z = String(code ?? "").replace(/\D/g, "");
  return z.length === 6 ? `${z.slice(0, 3)} ${z.slice(3)}` : z;
}

/**
 * Name for buttons that have the same name in every row ("Retry", "Cancel", "Merge"): otherwise VoiceOver lists
 * them ten times without context (rotor "Buttons"). `kind`: job | group.
 */
export function buttonName(kind, action, x = {}) {
  if (kind === "job") {
    const what = [x.kind, x.title_name || x.title_id || x.file_id].filter(Boolean).join(", ");
    return tx("kbd.button_job", { action, id: x.id, what: what ? ` (${what})` : "" });
  }
  if (kind === "group") {
    const names = (x.title || []).map((t) => t.title || t.id).filter(Boolean);
    return `${action}: ${names.join(tx("kbd.and"))}`;
  }
  return action;
}

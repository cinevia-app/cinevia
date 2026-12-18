// Connection to the server: address, token, requests, errors by `code`.
// Without DOM; runs in the browser and under Node (tests). Numbers like G3 refer to
// the conformance list (protocol/conformance.md).

import { messageText } from "./messages.js";
import { t as tx } from "./language.js";

export const CLIENT = { name: "reference-web", version: "0.1.0" };

/** Error response of the server (application/problem+json, RFC 9457). G3: `code` is what is evaluated. */
export class ProtocolError extends Error {
  constructor(status, problem = {}, header = {}) {
    super(messageText(problem.detail_code, problem.detail_values, problem.detail) || problem.title || `HTTP ${status}`);
    this.name = "ProtocolError";
    this.status = status;
    this.code = problem.code || "unknown";
    this.detail = problem.detail || null;
    // Messages: finer code with values; equal to `code` if the server knows no finer one
    this.detailCode = problem.detail_code || null;
    this.detailValues = problem.detail_values || null;
    this.current = problem.current ?? null;
    // 409 scan_running: the job that is already running
    this.jobId = problem.job_id ?? null;
    const ra = header["retry-after"];
    this.retryAfter = ra != null && ra !== "" && !Number.isNaN(Number(ra)) ? Number(ra) : null;
  }

  /** G4: what the user can do. */
  get hint() {
    switch (this.status) {
      case 401: return tx("conn.401");
      case 403: return this.code === "origin_rejected"
        ? tx("conn.origin")
        : tx("conn.403");
      case 404: return tx("conn.404");
      case 409: return tx("conn.409");
      case 429:
      case 503: return this.retryAfter ? tx("conn.later_in", { s: this.retryAfter }) : tx("conn.later");
      default: return null;
    }
  }

  /** The server does not know the path at all (feature missing), as opposed to a missing object. */
  get pathMissing() {
    if (this.detailCode && this.detailCode !== this.code) return this.detailCode === "path_unknown";
    return this.status === 404 && /\b(path|Pfad)\b/i.test(this.detail || ""); // language-check: german-data
  }
}

/**
 * The request did not arrive or the response was not readable. In the browser that almost always means:
 * CORS missing, certificate not accepted, server off or wrong address. The browser does not reveal
 * the reason (fetch only throws TypeError).
 */
export class ConnectionError extends Error {
  constructor(url, cause) {
    super(tx("conn.no_connection", { url }));
    this.name = "ConnectionError";
    this.url = url;
    this.cause = cause;
  }

  get hint() {
    return tx("conn.no_response");
  }
}

/** User input to a base URL without a trailing slash. Empty means: this page itself. */
export function normalizeAddress(input) {
  let s = (input || "").trim();
  if (!s) return "";
  if (!/^https?:\/\//i.test(s)) s = "https://" + s;
  s = s.replace(/\/+$/, "");
  s = s.replace(/\/api\/v[12]$/, "");   // also /api/v1 from addresses saved before protocol 2
  return s;
}

/** Point in time per RFC 3339 in UTC without fractions (G6). */
export function nowRFC3339(date = new Date()) {
  return date.toISOString().replace(/\.\d{3}Z$/, "Z");
}

export class Connection {
  /**
   * @param {object} o
   * @param {string} [o.base] e.g. "https://192.168.178.148:48443"; "" = same origin
   * @param {string|null} [o.token]
   * @param {Function} [o.fetch]
   */
  constructor({ base = "", token = null, fetch: f } = {}) {
    this.base = normalizeAddress(base);
    this.token = token;
    this.fetch = f || globalThis.fetch.bind(globalThis);
  }

  /** Absolute or page-relative URL for a path under /api/v2 (or for a full /api/v2/... path). */
  url(path, query) {
    const p = path.startsWith("/api/") ? path : "/api/v2" + path;
    let u = this.base + p;
    if (query) {
      const q = Object.entries(query)
        .filter(([, w]) => w !== undefined && w !== null && w !== "")
        .flatMap(([k, w]) => (Array.isArray(w) ? w : [w]).map((x) => `${encodeURIComponent(k)}=${encodeURIComponent(x)}`))
        .join("&");
      if (q) u += (u.includes("?") ? "&" : "?") + q;
    }
    return u;
  }

  /**
   * One request. JSON both ways; errors as ProtocolError (G3) or ConnectionError.
   * G7 (User-Agent) is impossible in the browser: the header is forbidden there.
   */
  async request(method, path, { json, query, header = {}, withoutToken = false, signal } = {}) {
    const url = this.url(path, query);
    const h = { Accept: "application/json, application/problem+json", ...header };
    if (this.token && !withoutToken) h.Authorization = `Bearer ${this.token}`;
    let body;
    if (json !== undefined) {
      h["Content-Type"] = "application/json";
      body = JSON.stringify(json);
    }
    let response;
    try {
      response = await this.fetch(url, { method: method, headers: h, body, signal, cache: "no-store" });
    } catch (e) {
      if (e && e.name === "AbortError") throw e;
      throw new ConnectionError(url, e);
    }
    const headerLines = {};
    response.headers.forEach((w, k) => { headerLines[k.toLowerCase()] = w; });
    const type = headerLines["content-type"] || "";
    let data = null;
    if (response.status !== 204 && method !== "HEAD") {
      const text = await response.text();
      if (text && type.includes("json")) {
        try { data = JSON.parse(text); } catch { data = null; }
      } else {
        data = text || null;
      }
    }
    if (!response.ok) throw new ProtocolError(response.status, data && typeof data === "object" ? data : {}, headerLines);
    return { status: response.status, data, header: headerLines };
  }

  async get(path, query) { return (await this.request("GET", path, { query })).data; }

  /**
   * An image (`/titles/{id}/images/...`) as a blob. `<img src>` cannot send a token, hence fetch with
   * Authorization; `null` if the image does not exist (404) or the response is not an image.
   */
  async image(path, { signal } = {}) {
    const h = { Accept: "image/*" };
    if (this.token) h.Authorization = `Bearer ${this.token}`;
    let response;
    try {
      response = await this.fetch(this.url(path), { headers: h, signal });
    } catch (e) {
      if (e && e.name === "AbortError") throw e;
      throw new ConnectionError(this.url(path), e);
    }
    if (response.status === 404) return null;
    if (!response.ok) {
      const text = await response.text();
      let d = {};
      try { d = JSON.parse(text); } catch { /* not JSON */ }
      throw new ProtocolError(response.status, d, {});
    }
    const type = response.headers.get("content-type") || "";
    return type.startsWith("image/") ? await response.blob() : null;
  }

  /**
   * G1: `GET /server`; protocol major version 2 must be among `protocol_versions`. Transition: the server
   * already serves /api/v2 but still reports only `1.0.0-rc.1` (CineviaProtocol WireProtocol.version), so major
   * version 1 is accepted as well until it reports 2.
   * @returns {Promise<object>} ServerInfo
   */
  async checkServer() {
    const s = (await this.request("GET", "/server", { withoutToken: true })).data;
    const versions = s?.protocol_versions || (s?.protocol_version ? [s.protocol_version] : []);
    if (!versions.some((v) => ["2", "1"].includes(String(v).split(".")[0]))) {
      const e = new Error(tx("conn.version", { versions: versions.join(", ") || tx("conn.unknown") }));
      e.name = "VersionError";
      throw e;
    }
    return s;
  }
}

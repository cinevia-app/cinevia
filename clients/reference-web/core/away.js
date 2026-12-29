// Access from the internet: configuration and check from outside (openapi.yaml /away, permission manage). No DOM.

import { ProtocolError } from "./connection.js";
import { t as tx } from "./language.js";

/** What is set up; null: not allowed, an older server, or one that cannot switch it (no TLS). */
export async function awayInfo(v) {
  try {
    const a = await v.get("/away");
    return a?.port || a?.suggested_port ? a : null;
  } catch (e) {
    if (e instanceof ProtocolError && (e.status === 403 || e.status === 404)) return null;
    throw e;
  }
}

/** Takes effect at once; missing fields stay. @returns the new state */
export async function changeAway(v, change) {
  return (await v.request("PATCH", "/away", { json: change })).data;
}

/** Addresses from the input field; people paste whole web addresses. */
export function awayAddresses(text) {
  return text.split(/[\s,;]+/).map((a) => a.replace(/^[a-z]+:\/\//i, "").replace(/\/.*$/, "")).filter(Boolean);
}

/** For the input field: without the port the server adds anyway. */
export function awayAddressText(info) {
  return (info.addresses || []).map((a) => a.endsWith(`:${info.port}`) ? a.slice(0, -`:${info.port}`.length) : a).join(", ");
}

/** What has to be forwarded where. */
export function awayRouter(info, homePort) {
  return tx(info.local_address ? "away.router" : "away.router_unknown", { port: info.port, computer: info.local_address ?? "", normal: homePort });
}

export async function checkAway(v) {
  return (await v.request("POST", "/away/check")).data;
}

const KNOWN = ["reachable", "other_address", "other_device", "closed", "too_many", "unavailable"];

/** Sentence for a result; `good` only if invitations work as configured. */
export function awayResult(c, info) {
  const status = KNOWN.includes(c?.status) ? c.status : "unavailable";
  const name = status === "other_address" && !info?.addresses?.length ? "no_address" : status;
  const address = c?.address?.includes(":") ? `[${c.address}]` : c?.address;
  // The router lets it through, only the address is missing or wrong: offer the one seen from outside
  const use = status === "other_address" && address ? `${address}:${c.port}` : null;
  return { good: status === "reachable", use, text: tx(`away.${name}`, { address: address ?? "", port: c?.port ?? "", inner: info?.port ?? "" }) };
}

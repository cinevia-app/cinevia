// Reads the part of an invitation link behind "#" (format: InvitationLink in CineviaProtocol). Browsers do not send that part, and
// this page does not pass it on to anybody either: it has no network access at all (Content-Security-Policy).

// The alphabet of InvitationCode; a code that does not fit is not shown
const CODE = /^[0-9A-HJKMNP-TV-Z]{20}$/;

/** Server name and code (in groups of four, or null) of a complete invitation, or null. */
export function readInvitation(hash) {
  if (typeof hash !== "string" || hash.length > 4096 || !hash.startsWith("#")) return null;
  const f = new Map();
  for (const part of hash.slice(1).split("&")) {
    const i = part.indexOf("=");
    if (i < 1 || f.has(part.slice(0, i))) return null;
    try { f.set(part.slice(0, i), decodeURIComponent(part.slice(i + 1))); } catch { return null; }
  }
  if (f.get("v") !== "1" || !f.get("a") || !f.get("k") || !f.get("i") || f.get("s")?.length !== 43) return null;
  const c = f.get("c") || "";
  return { name: (f.get("n") || "").slice(0, 64), code: CODE.test(c) ? c.match(/.{4}/g).join("-") : null };
}

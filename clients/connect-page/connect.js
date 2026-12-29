import { readInvitation } from "./invitation.js";
import { TEXTS } from "./texts.js";

const $ = (id) => document.getElementById(id);

function show() {
  const language = (navigator.languages || [navigator.language]).map((l) => l.slice(0, 2)).find((l) => TEXTS[l]) || "en";
  const t = TEXTS[language];
  document.documentElement.lang = language;
  const invitation = readInvitation(location.hash);
  $("header").textContent = invitation ? t.header(invitation.name) : t.bad_header;
  $("text").textContent = invitation ? t.text : t.bad;
  $("ways").hidden = !invitation;
  // No automatic jump: whoever opens the page decides
  if (invitation) $("open").href = `cinevia://connect${location.hash}`;
  $("code").textContent = invitation?.code || "";
  $("tv").hidden = !invitation?.code;
  $("tv_none").hidden = !!invitation?.code;
  $("shared").textContent = "";
  $("share").onclick = () => share(t);
  for (const id of ["open", "store", "after", "tv_header", "tv_help", "tv_none", "share_header", "share_help", "share", "trust", "private", "imprint", "privacy"]) $(id).textContent = t[id];
  $("imprint").href = t.imprint_page;
  $("privacy").href = t.privacy_page;
}

// Only on a tap. The address of this page is the invitation; the browser hands it to the app the person chooses, not to us.
async function share(t) {
  if (navigator.share) {
    try { await navigator.share({ url: location.href }); return; } catch (e) { if (e.name === "AbortError") return; }
  }
  try { await navigator.clipboard.writeText(location.href); $("shared").textContent = t.copied; } catch { $("shared").textContent = t.copy_by_hand; }
}

addEventListener("hashchange", show);
show();

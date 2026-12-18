// node --test test/   (Node 20+, no packages): subtitle group in HLS (core/text-tracks.js, server session 40)
import { test } from "node:test";
import assert from "node:assert/strict";
import { setLanguage } from "../core/language.js";
setLanguage("en");   // the expectations here are English; German in test/language.test.mjs

import { textTracks, textTrackText, forcedTextTrack, defaultTextTrack, choiceFrom } from "../core/text-tracks.js";
import { loadSubtitleChoice, saveSubtitleChoice, loadConnection, loadLanguage } from "../core/storage.js";

// How WebKit shows the server's group `ut`: MKV tracks and subtitle files (NAME from HLS.swift)
const GROUP = [
  { kind: "metadata", language: "", label: "id3" },
  { kind: "subtitles", language: "de", label: "de" },
  { kind: "forced", language: "en", label: "en forced" },
  { kind: "captions", language: "de", label: "de SDH (file)" },
  { kind: "subtitles", language: "en", label: "en (file)" },
  { kind: "forced", language: "de", label: "de forced (file)" },
];

test("recognize the group's tracks: forced, SDH, file, index in textTracks", () => {
  const s = textTracks(GROUP);
  assert.deepEqual(s.map((x) => x.index), [1, 2, 3, 4, 5]);
  assert.deepEqual(s.map((x) => x.forced), [false, true, false, false, true]);
  assert.deepEqual(s.map((x) => x.sdh), [false, false, true, false, false]);
  assert.deepEqual(s.map((x) => x.file), [false, false, true, true, true]);
  // Safari without a kind "forced" of its own: the name says it
  assert.equal(textTracks([{ kind: "subtitles", language: "en", label: "en forced (file)" }])[0].forced, true);
  assert.equal(textTracks([{ kind: "subtitles", language: "en", label: "English Forced" }])[0].forced, true);
  assert.equal(textTracks([{ kind: "subtitles", language: "de", label: "de SDH" }])[0].sdh, true);
  // labels of older servers
  const old = textTracks([{ kind: "subtitles", language: "en", label: "en erzwungen (Datei)" }])[0]; // language-check: german-data
  assert.equal(old.forced, true);
  assert.equal(old.file, true);
  assert.deepEqual(textTracks(null), []);
});

test("label without duplication", () => {
  const [de, en, sdh] = textTracks(GROUP);
  assert.equal(textTrackText(de), "de");
  assert.equal(textTrackText(en), "en forced");
  assert.equal(textTrackText(sdh), "de SDH (file)");
  assert.equal(textTrackText({ label: "German", language: "de", forced: true, sdh: false }), "German (de, forced)");
  assert.equal(textTrackText({ label: "", language: null }), "Track");
});

test("forced track by the audio language", () => {
  const s = textTracks(GROUP);
  assert.equal(forcedTextTrack(s, "en"), 2);
  assert.equal(forcedTextTrack(s, "ger"), 5);
  assert.equal(forcedTextTrack(s, "de-DE"), 5);
  assert.equal(forcedTextTrack(s, "fr"), null);
  // without an audio language only if there is exactly one
  assert.equal(forcedTextTrack(s, null), null);
  assert.equal(forcedTextTrack(s.filter((x) => x.index !== 5), null), 2);
});

test("default: remembered language, otherwise forced automatically; off means forced only", () => {
  const s = textTracks(GROUP);
  // nothing remembered: forced one in the audio language, automatically
  assert.deepEqual(defaultTextTrack(s, { audioLanguage: "en" }), { index: 2, auto: true });
  assert.deepEqual(defaultTextTrack(s, { audioLanguage: "fr" }), { index: null, auto: false });
  // German remembered: the full German track, not SDH and not forced
  assert.deepEqual(defaultTextTrack(s, { choice: { language: "de", sdh: false }, audioLanguage: "en" }), { index: 1, auto: false });
  // German SDH remembered: the SDH track; English: the file (the only one not forced)
  assert.deepEqual(defaultTextTrack(s, { choice: { language: "de", sdh: true } }), { index: 3, auto: false });
  assert.deepEqual(defaultTextTrack(s, { choice: { language: "eng", sdh: true } }), { index: 4, auto: false });
  // a remembered language the film does not have: as without a choice
  assert.deepEqual(defaultTextTrack(s, { choice: { language: "fr", sdh: false }, audioLanguage: "de" }), { index: 5, auto: true });
  // off: forced inserts in the audio language anyway
  assert.deepEqual(defaultTextTrack(s, { choice: { off: true }, audioLanguage: "de" }), { index: 5, auto: true });
  assert.deepEqual(defaultTextTrack([], { choice: { language: "de" } }), { index: null, auto: false });
});

test("remember the choice: language and SDH or off, forced ones not", () => {
  const s = textTracks(GROUP);
  assert.deepEqual(choiceFrom(null), { off: true });
  assert.deepEqual(choiceFrom(s[0]), { language: "de", sdh: false });
  assert.deepEqual(choiceFrom(s[2]), { language: "de", sdh: true });
  assert.equal(choiceFrom(s[1]), null);
  assert.equal(choiceFrom({ language: null, forced: false }), null);
});

function fakeStorage(data) {
  globalThis.localStorage = { getItem: (k) => data.get(k) ?? null, setItem: (k, v) => data.set(k, String(v)), removeItem: (k) => data.delete(k) };
}

test("choice in localStorage", () => {
  const data = new Map();
  fakeStorage(data);
  try {
    assert.equal(loadSubtitleChoice(), null);
    saveSubtitleChoice({ language: "de", sdh: true });
    assert.deepEqual(loadSubtitleChoice(), { language: "de", sdh: true });
    saveSubtitleChoice({ off: true });
    assert.deepEqual(loadSubtitleChoice(), { off: true });
    data.set("reference-web.subtitles", "{broken");
    assert.equal(loadSubtitleChoice(), null);
    saveSubtitleChoice(null);
    assert.equal(data.has("reference-web.subtitles"), false);
  } finally { delete globalThis.localStorage; }
});

test("entries saved before the rename are read once and moved to the new keys", () => {
  const data = new Map([
    ["referenz-web.verbindung", JSON.stringify({ basis: "https://pi:48443", token: "mh1_x", tokenId: "tok-1", rechte: ["read"] })], // language-check: german-data
    ["referenz-web.untertitel", JSON.stringify({ sprache: "de", sdh: true })], // language-check: german-data
    ["referenz-web.sprache", "de"], // language-check: german-data
  ]);
  fakeStorage(data);
  try {
    assert.deepEqual(loadConnection(), { base: "https://pi:48443", token: "mh1_x", tokenId: "tok-1", permissions: ["read"] });
    assert.deepEqual(loadSubtitleChoice(), { language: "de", sdh: true });
    assert.equal(loadLanguage(), "de");
    assert.deepEqual([...data.keys()].sort(), ["reference-web.connection", "reference-web.language", "reference-web.subtitles"]);
  } finally { delete globalThis.localStorage; }
});

#!/usr/bin/env node
// Language check: all code, identifiers, comments, docs and commit messages are English.
// Fails on umlauts/sharp s and on typical German words in every tracked text file, except the files listed in
// scripts/language-check/allow.txt (German translations, the LegacyV1 wire-compat module, internal files).
//
//   node scripts/language-check.mjs            check the repository
//   node scripts/language-check.mjs FILE...    check only these files
// Fixed data identifiers (job ID prefix, release asset names, ...) are listed in scripts/language-check/data.txt.
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { dirname, join, relative } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, "..");
const list = (name) => readFileSync(join(here, "language-check", name), "utf8").split("\n").map((l) => l.trim()).filter((l) => l && !l.startsWith("#"));

const stems = list("german-stems.txt").map((s) => s.toLowerCase());
const words = new Set(list("german-words.txt").map((s) => s.toLowerCase()));
const allow = list("allow.txt").map((g) => new RegExp("^" + g.split("**/").join("\u0000").split("**").join("\u0001")
  .replace(/[.+^${}()|[\]\\]/g, "\\$&").replace(/\*/g, "[^/]*").replace(/\?/g, "[^/]")
  .split("\u0000").join("(?:.*/)?").split("\u0001").join(".*") + "$"));

const data = list("data.txt").map((r) => new RegExp(r, "g"));

const BINARY = /\.(png|jpe?g|gif|ico|icns|pdf|zip|gz|tgz|woff2?|ttf|otf|mp4|mkv|mov|m2ts|ts|vob|mpls|clpi|ifo|bup|iso|img|sup|mka|bin|sqlite)$/i;
const SKIP = new Set(["package-lock.json"]);

function files() {
  const args = process.argv.slice(2);
  if (args.length) return args.map((f) => relative(root, join(process.cwd(), f)));
  return execFileSync("git", ["ls-files", "--cached", "--others", "--exclude-standard"], { cwd: root }).toString().split("\n").filter(Boolean);
}

/** Splits text into word tokens: on non-letters, at camelCase and at snake_case / kebab-case boundaries. */
function tokens(line) {
  return line.split(/[^A-Za-z]+/).flatMap((w) => w.split(/(?<=[a-z])(?=[A-Z])/)).filter(Boolean);
}

const findings = [];
for (const file of files()) {
  if (BINARY.test(file) || SKIP.has(file) || allow.some((r) => r.test(file))) continue;
  // The path itself (file and folder names) is checked like a line.
  for (const t of tokens(file)) {
    const lower = t.toLowerCase();
    const stem = stems.find((s) => lower.startsWith(s));
    if (stem || words.has(lower)) findings.push(`${file}: German name "${t}" in the path`);
  }
  let text;
  try { text = readFileSync(join(root, file), "utf8"); } catch { continue; }
  text.split("\n").forEach((line, i) => {
    const where = `${file}:${i + 1}`;
    // Test data that must be German (German titles, file names, language names) carries this marker.
    if (line.includes("language-check: german-data")) return;
    // Fixed identifiers that are data (scripts/language-check/data.txt) are not language.
    const text = data.reduce((l, r) => l.replace(r, " "), line);
    const umlaut = /[\u00e4\u00f6\u00fc\u00c4\u00d6\u00dc\u00df]/.exec(text);
    if (umlaut) findings.push(`${where}: umlaut "${umlaut[0]}"`);
    for (const t of tokens(text)) {
      const lower = t.toLowerCase();
      const stem = stems.find((s) => lower.startsWith(s));
      if (stem) findings.push(`${where}: German word "${t}" (stem ${stem})`);
      else if (words.has(lower) && t !== t.toUpperCase()) findings.push(`${where}: German word "${t}"`);
    }
  });
}

if (findings.length) {
  console.error(findings.join("\n"));
  console.error(`\nlanguage-check: ${findings.length} finding(s). Code and docs are English; German belongs only in the files of scripts/language-check/allow.txt.`);
  process.exit(1);
}
console.log("language-check: 0 findings");

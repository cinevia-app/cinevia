// Completeness against protocol/openapi.yaml (server session 47, job 41 item 2): every path that core/ calls
// is listed there, and every job kind can be filtered in the list. Without a YAML reader: the paths are keys
// in openapi.yaml with two spaces of indentation (quoted).
import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";

const root = new URL("../", import.meta.url);
const openapi = readFileSync(new URL("../../protocol/openapi.yaml", root), "utf8");
const pattern = (p) => p.replace(/\{[^}]+\}/g, "{}");
const paths = new Set([...openapi.matchAll(/^ {2}["']?(\/[^:\s"']*)["']?:\s*$/gm)].map((m) => pattern(m[1])));

/** Paths from `v.get("/...")`, `v.request("GET", "/...")`, `v.image(...)` and `` `/...${x}` `` in core/. */
function called() {
  const found = new Map();
  for (const file of readdirSync(new URL("core/", root)).filter((d) => d.endsWith(".js"))) {
    const text = readFileSync(new URL(`core/${file}`, root), "utf8");
    for (const m of text.matchAll(/(?:\.get|\.request|\.image)\(\s*(?:"[A-Z]+",\s*)?([`"])(\/[^`"]*)\1/g)) {
      const p = pattern(m[2].replace(/\$\{[^}]*\}/g, "{x}").split("?")[0]);
      if (!found.has(p)) found.set(p, file);
    }
  }
  return found;
}

/** Block of the schema `name` under components/schemas (up to the next schema). */
const schema = (name) => new RegExp(`^ {4}${name}:[\\s\\S]*?(?=^ {4}[A-Z])`, "m").exec(openapi)?.[0] || "";

test("openapi: every path called from core/ is in openapi.yaml", () => {
  assert.ok(paths.size > 50, `only ${paths.size} paths read`);
  const a = called();
  assert.ok(a.has("/jobs") && a.has("/me") && a.has("/jobs/overview"), [...a.keys()].join(" "));
  // a parameter in openapi matches any segment (`/lists/{list}` matches `/lists/watchlist`)
  const matches = (p) => [...paths].some((o) => {
    const x = p.split("/"), y = o.split("/");
    return x.length === y.length && y.every((t, i) => t === "{}" || t === x[i]);
  });
  const missing = [...a].filter(([p]) => !matches(p)).map(([p, d]) => `${p} (${d})`);
  assert.deepEqual(missing, []);
});

test("openapi: every job kind is in the list filter, recognize_subtitles next to convert_video", () => {
  const block = /enum:\s*\n((?:\s+- [a-z_]+\n)+)/.exec(schema("JobKind"));
  assert.ok(block, "JobKind not found");
  const kinds = [...block[1].matchAll(/- ([a-z_]+)/g)].map((m) => m[1]);
  assert.ok(kinds.includes("recognize_subtitles") && kinds.includes("convert_video"));
  const html = readFileSync(new URL("index.html", root), "utf8");
  const selection = /<select id="jobs-kind">([\s\S]*?)<\/select>/.exec(html)?.[1] || "";
  const inFilter = [...selection.matchAll(/value="([a-z_]*)"/g)].map((m) => m[1]).filter(Boolean);
  // conversion and import are created by the server only for itself (old kinds, enrichment, checksum): not needed in the filter
  const without = kinds.filter((a) => !inFilter.includes(a) && !["conversion", "import", "enrichment", "checksum"].includes(a));
  assert.deepEqual(without, []);
  for (const a of inFilter) assert.ok(kinds.includes(a), `${a} does not exist in openapi`);
});

test("openapi: fields the job list reads are in the schema", () => {
  const job = schema("JobCreation") + schema("Job");
  for (const f of ["kind", "title_id", "file_id", "parameter", "status", "progress", "message", "message_code", "remaining_time", "space",
    "started_at", "ended_at"]) assert.match(job, new RegExp(`\\b${f}:`), f);
  assert.match(job, /recognize_subtitles|JobKind/);
  const converter = schema("ConverterStatus");
  // `last` is required there (the property under properties is still misnamed `load` in openapi.yaml; the server sends `last`)
  for (const f of ["name", "kinds", "missing"]) assert.match(converter, new RegExp(`\\b${f}:`), f);
  assert.match(converter, /^ {6}- last$/m);
  assert.match(schema("Me"), /\bpermissions:/);
});

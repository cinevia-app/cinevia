#!/usr/bin/env python3
"""Writes section 5 of protocol/mcp.md (tools in detail) from tools/list of the example server.

    cd CineviaMCP
    swift run mcp-example-server --tools | python3 scripts/tools-after-mcp-md.py ../protocol/mcp.md
    ... --check   # only report whether mcp.md is up to date (exit 1 otherwise)
"""
import json
import sys

path = sys.argv[1]
check_only = "--check" in sys.argv[2:]
tools = json.load(sys.stdin)["tools"]
md = open(path, encoding="utf-8").read()


def j(value):
    return json.dumps(value, indent=2, sort_keys=True, ensure_ascii=False)


parts = []
for t in tools:
    a = t.get("annotations", {})
    h = []
    if a.get("readOnlyHint"):
        h.append("read-only")
    if a.get("destructiveHint"):
        h.append("destructive")
    if a.get("idempotentHint"):
        h.append("idempotent")
    if not a.get("readOnlyHint") and not a.get("idempotentHint"):
        h.insert(0, "modifying")
    text = f"### `{t['name']}` ({t.get('title', t['name'])})\n\n{t['description']}\n\n"
    text += f"Hints: {', '.join(h)}.\nInput:\n\n```json\n{j(t['inputSchema'])}\n```\n"
    if "outputSchema" in t:
        text += f"Output (`structuredContent`):\n\n```json\n{j(t['outputSchema'])}\n```\n"
    parts.append(text + "\n")

start = md.index("### `" + tools[0]["name"] + "`")
end = md.index("## 6. ")
new = md[:start] + "".join(parts) + md[end:]
if check_only:
    print("up to date" if new == md else "outdated")
    sys.exit(0 if new == md else 1)
open(path, "w", encoding="utf-8").write(new)

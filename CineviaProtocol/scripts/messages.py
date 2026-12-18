#!/usr/bin/env python3
"""Writes protocol/messages.md from CineviaProtocol/Sources/CineviaProtocol/MessageCatalog+English.swift."""
import pathlib, re, sys
root = pathlib.Path(__file__).resolve().parents[2]
source = (root / "CineviaProtocol/Sources/CineviaProtocol/MessageCatalog+English.swift").read_text()
start = source.index("public static let english")
part = source[start:source.index("    ]\n", start)]
z = ["# Message codes", "",
     "Texts that the server generates carry a stable code next to the English text and, if the",
     "text contains values, the values as an object: `detail` with `detail_code` and `detail_values` (errors),",
     "`text` with `text_code` and `text_values` (reasons and suggestion in negotiation), `reason` with",
     "`reason_code` and `reason_values` (review list, duplicates), `value` with `value_code` and `value_values`",
     "(evidence whose value is a server text), `message` with `message_code` and `message_values`",
     "(jobs: messages of the server and codes that the converter sends with `PUT /jobs/{id}/progress`)",
     "and `fields[].message_code`.", "",
     "Rules for clients: translate by the code and replace `{name}` with the value (join lists with",
     "\", \"); an unknown code means: show the English text. Codes keep their",
     "meaning, new ones are added. If `detail_code` equals `code` in an error, there is no finer",
     "message (yet). `reason_values` of the review list also carry `trust` (percent),",
     "which the text appends as \", trust n %\". A `hint` of a capability rule is",
     "only in `text` (in parentheses), not in the values. Numbers are JSON numbers in the values;",
     "clients format them for their language.", "",
     "Partial messages: if the values contain `name_code` (and `name_values`) next to `name`, the value",
     "is itself a message; clients translate it first and insert its text for `{name}`. This way",
     "`field_invalid` carries the reason as `message` with `message_code` (e.g. `range_between` with `from`, `to`).",
     "Values named `reason` in `poster_not_fetchable`, `header_unreadable`, `file_unreadable_reason`",
     "and `result_not_written` are error texts of the system and stay untranslated.", "",
     "`CineviaProtocol/scripts/messages.py` writes this page from `MessageCatalog+English.swift`.", ""]
for line in part.splitlines():
    k = re.match(r'\s*// (.*)', line)
    if k:
        z += ["", f"## {k.group(1)}", "", "| Code | English | Values |", "|---|---|---|"]
        continue
    m = re.match(r'\s*"([a-z_0-9]+)": "(.*)",\s*$', line)
    if m:
        values = ", ".join(f"`{w}`" for w in dict.fromkeys(re.findall(r"\{([a-z_0-9]+)\}", m.group(2))))
        text = m.group(2).replace("\\'", "'").replace('\\"', '"').replace("|", "\\|")
        z.append(f"| `{m.group(1)}` | {text} | {values} |")
(root / "protocol/messages.md").write_text("\n".join(z) + "\n")
print(sum(1 for x in z if x.startswith("| `")), "codes")

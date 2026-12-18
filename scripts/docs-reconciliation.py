"""Docs reconciliation (server session 23): every path and every method from protocol/openapi.yaml against the
endpoint table in docs/server.md ("Endpoints under /api/v2") and the other way round.

    python3 -I scripts/docs-reconciliation.py        # exit 0 without differences, otherwise 1 with a list

Without a YAML library: the paths are keys in openapi.yaml indented by two spaces under `paths:`, the
methods by four (paths may be quoted). Parameters are named differently in the two sources ({title_id}, {id}); the
reconciliation treats every parameter as `{}`. A table row in server.md may name several paths
(`/sources`, `/sources/{id}`) and methods such as "GET, HEAD" or "GET, PUT, DELETE".
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
METHODS = {"get", "put", "post", "delete", "patch", "head"}


def norm(p):
    return re.sub(r"\{[^}]*\}", "{}", p.rstrip("/") or "/")


def openapi():
    out, path, in_paths = {}, None, False
    for z in open(os.path.join(ROOT, "protocol/openapi.yaml"), encoding="utf-8"):
        if z.startswith("paths:"):
            in_paths = True
            continue
        if in_paths and re.match(r"^\S", z):
            break
        if not in_paths:
            continue
        m = re.match(r"^  \"?(/[^:\"]*)\"?:\s*$", z)
        if m:
            path = norm(m.group(1))
            out.setdefault(path, set())
            continue
        m = re.match(r"^    ([a-z]+):", z)
        if m and path and m.group(1) in METHODS:
            out[path].add(m.group(1).upper())
    return out


def server_md():
    out = {}
    text = open(os.path.join(ROOT, "docs/server.md"), encoding="utf-8").read()
    for z in text.splitlines():
        if not z.startswith("| `/"):
            continue
        columns = [s.strip() for s in z.strip("|").split("|")]
        if len(columns) < 2:
            continue
        methods = {m.strip().upper() for m in re.split(r"[,/ ]+", columns[1]) if m.strip().lower() in METHODS}
        for p in re.findall(r"`(/[^`]*)`", columns[0]):
            p = p.split("?")[0]
            out.setdefault(norm(p), set()).update(methods)
    return out


def main():
    a, s = openapi(), server_md()
    errors = []
    def described(q):
        return q in s or any(len(q.split("/")) == len(p.split("/"))
                             and all(x == y or x == "{}" for x, y in zip(q.split("/"), p.split("/"))) for p in s)
    for p in sorted(a):
        if not described(p):
            errors.append("only in openapi.yaml: %s %s" % (p, ",".join(sorted(a[p]))))
            continue
        if p not in s:
            continue
        for m in sorted(a[p] - s[p] - {"HEAD"}):
            errors.append("method only in openapi.yaml: %s %s" % (m, p))
        for m in sorted(s[p] - a[p] - {"HEAD"}):
            errors.append("method only in server.md: %s %s" % (m, p))
    # server.md spells out some parameters (`/titles/{id}/images/poster` for `.../images/{kind}`)
    for p in sorted(set(s) - set(a)):
        matches = [q for q in a if len(q.split("/")) == len(p.split("/"))
                  and all(x == y or x == "{}" for x, y in zip(q.split("/"), p.split("/")))]
        if matches:
            for q in matches:
                extra = s[p] - a[q] - {"HEAD"}
                if extra:
                    errors.append("method only in server.md: %s %s" % (",".join(sorted(extra)), p))
            continue
        errors.append("only in server.md: %s %s" % (p, ",".join(sorted(s[p]))))
    print("%d paths in openapi.yaml, %d in server.md, %d differences" % (len(a), len(s), len(errors)))
    for f in errors:
        print("  " + f)
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())

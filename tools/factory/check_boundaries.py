#!/usr/bin/env python3
"""Hard structural rules for the repo. Zero tokens, cannot be forgotten by an agent.

Config format (one rule per line; ' :: ' starts the message shown on failure):

    forbid <text|import|dep> <regex> in <globs> [except <globs>] :: <what to do instead>

  text    regex searched in every line of every matched file
  import  regex tested only against lines that import/include something
  dep     regex searched in the dependency file(s) named by <globs> (e.g. pubspec.lock)

Globs are relative to the repo root; '*' stays in one directory, '**' crosses directories,
'{a,b}' is not supported — separate globs with commas instead.

Usage: check_boundaries.py [--config tools/factory/boundaries.config] [--root .] [--list]
Exit 0 = clean, 1 = violations (or bad config).
"""
import argparse
import os
import re
import sys
from pathlib import Path

IMPORT_LINE = re.compile(r"^\s*(?:import|export|part|from|#\s*include|use|.*\brequire)\b")
SKIP_DIRS = {".git", ".dart_tool", "build", "node_modules", ".venv", "venv", ".idea", ".gradle"}
RULE_RE = re.compile(
    r"^forbid\s+(text|import|dep)\s+(.*?)\s+in\s+(.*?)(?:\s+except\s+(.*))?$"
)


def glob_to_regex(pattern: str) -> re.Pattern:
    out, i = [], 0
    while i < len(pattern):
        c = pattern[i]
        if c == "*":
            if pattern[i : i + 2] == "**":
                out.append(".*")
                i += 2
                if i < len(pattern) and pattern[i] == "/":
                    i += 1
                    out[-1] = "(?:.*/)?"  # '**/' matches whole directories only
                continue
            out.append("[^/]*")
        elif c == "?":
            out.append("[^/]")
        else:
            out.append(re.escape(c))
        i += 1
    return re.compile("^" + "".join(out) + "$")


def parse_rules(path: Path):
    rules, errors = [], []
    for n, raw in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        msg = ""
        if " :: " in line:
            line, msg = line.split(" :: ", 1)
            msg = msg.strip()
        m = RULE_RE.match(line.strip())
        if not m:
            errors.append(f"{path}:{n}: cannot parse rule: {raw.strip()}")
            continue
        kind, pattern, globs, except_globs = m.groups()
        try:
            pat = re.compile(pattern)
        except re.error as exc:
            errors.append(f"{path}:{n}: bad regex {pattern!r}: {exc}")
            continue
        rules.append(
            {
                "line": n,
                "kind": kind,
                "pattern": pat,
                "raw": pattern,
                "globs": [glob_to_regex(g) for g in globs.split(",") if g.strip()],
                "except": [glob_to_regex(g) for g in (except_globs or "").split(",") if g.strip()],
                "msg": msg,
            }
        )
    return rules, errors


def iter_files(root: Path):
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS)
        for name in sorted(filenames):
            full = Path(dirpath) / name
            rel = full.relative_to(root).as_posix()
            yield rel, full


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--config", default="tools/factory/boundaries.config")
    ap.add_argument("--root", default=".")
    ap.add_argument("--list", action="store_true", help="print parsed rules and exit")
    args = ap.parse_args()

    root = Path(args.root).resolve()
    cfg = Path(args.config)
    if not cfg.is_absolute():
        cfg = cfg if cfg.exists() else root / cfg
    if not cfg.exists():
        print(f"boundary check: config not found: {cfg}", file=sys.stderr)
        return 1

    rules, errors = parse_rules(cfg)
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    if args.list:
        for r in rules:
            print(f"{r['line']}: {r['kind']} /{r['raw']}/")
        return 0

    files = list(iter_files(root))
    violations = []
    for rel, full in files:
        text = None
        for r in rules:
            matched = any(g.match(rel) for g in r["globs"])
            if not matched or any(e.match(rel) for e in r["except"]):
                continue
            if r["kind"] == "text":
                if text is None:
                    try:
                        text = full.read_text(encoding="utf-8", errors="replace")
                    except OSError:
                        text = ""
                for ln, line in enumerate(text.splitlines(), 1):
                    if r["pattern"].search(line):
                        violations.append((rel, ln, r, line.strip()[:140]))
                        break  # one report per file per rule
            elif r["kind"] == "import":
                if text is None:
                    try:
                        text = full.read_text(encoding="utf-8", errors="replace")
                    except OSError:
                        text = ""
                for ln, line in enumerate(text.splitlines(), 1):
                    if IMPORT_LINE.match(line) and r["pattern"].search(line):
                        violations.append((rel, ln, r, line.strip()[:140]))
                        break
            elif r["kind"] == "dep":
                if text is None:
                    try:
                        text = full.read_text(encoding="utf-8", errors="replace")
                    except OSError:
                        text = ""
                for ln, line in enumerate(text.splitlines(), 1):
                    if r["pattern"].search(line):
                        violations.append((rel, ln, r, line.strip()[:140]))
                        break

    if violations:
        print(f"BOUNDARY CHECK FAILED: {len(violations)} violation(s)")
        for rel, ln, r, snippet in violations:
            print(f"\n  {rel}:{ln}  [{r['kind']}] matches /{r['raw']}/")
            print(f"    > {snippet}")
            print(f"    FIX: {r['msg'] or 'see boundaries.config for the sanctioned alternative'}")
        print("\nRules live in tools/factory/boundaries.config — fix the code, do not bypass the check.")
        return 1
    print(f"boundary check OK ({len(files)} files, {len(rules)} rules)")
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""Keep the rules file short: every line is loaded into every session, and long files get ignored.

Counts what an agent loads at the start: CLAUDE.md or AGENTS.md, the files they pull in with
@imports, and .claude/rules/*.md files that have no 'paths:' header. A CLAUDE.md or AGENTS.md in a
subfolder is counted on its own. Blank lines and <!-- comments --> are free.

Usage: check_rules_file.py [--root .] [--max-lines 150] [--max-words 1500]
Exit 0 = within limits, 1 = too long.
"""
import argparse
import os
import re
import sys
from pathlib import Path

SKIP_DIRS = {".git", ".dart_tool", "build", "node_modules", ".venv", "venv", ".idea", ".gradle", "worktrees"}
FENCE = re.compile(r"^\s*(```|~~~)")
IMPORT = re.compile(r"(?<![\w@./])@((?:\\ |[^\s\\])+)")
MAX_HOPS = 4


def split_code(text: str):
    """Yield (is_code, line), with HTML comments outside code blocks removed."""
    fence, comment = None, False
    for line in text.splitlines():
        if fence:
            yield True, line
            if line.strip().startswith(fence):
                fence = None
            continue
        if not comment and (m := FENCE.match(line)):
            fence = m.group(1)
            yield True, line
            continue
        kept = ""
        while line:
            if comment:
                _, end, line = line.partition("-->")
                comment = not end
            else:
                before, start, line = line.partition("<!--")
                kept += before
                comment = bool(start)
        yield False, kept


def load(path: Path, root: Path, seen: dict, hops: int = 0) -> None:
    """Add path and everything it imports to seen: {file: (lines, words)}."""
    path = path.resolve()
    if path in seen or not path.is_file():
        return
    rows = [(code, line) for code, line in split_code(path.read_text(encoding="utf-8", errors="replace")) if line.strip()]
    seen[path] = (len(rows), sum(len(line.split()) for _, line in rows))
    if hops == MAX_HOPS:
        return
    for code, line in rows:
        if code:
            continue
        for ref in IMPORT.findall(re.sub(r"`[^`]*`", "", line)):
            target = path.parent / ref.replace("\\ ", " ")
            if not target.is_file():
                target = path.parent / ref.replace("\\ ", " ").rstrip(".,;:)")
            if target.resolve().is_relative_to(root):  # files outside the repo differ per machine
                load(target, root, seen, hops + 1)


def always_on_rules(root: Path):
    for p in sorted((root / ".claude" / "rules").rglob("*.md")):
        head = re.match(r"---\n(.*?)\n---", p.read_text(encoding="utf-8", errors="replace"), re.S)
        if not (head and re.search(r"^paths:", head.group(1), re.M)):
            yield p


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--root", default=".")
    ap.add_argument("--max-lines", type=int, default=150)
    ap.add_argument("--max-words", type=int, default=1500)
    args = ap.parse_args()
    root = Path(args.root).resolve()

    found, too_long = 0, False
    for dirpath, dirnames, _ in os.walk(root):
        dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIRS and d != ".claude")
        folder = Path(dirpath)
        loaded_by = {}
        for name, starts in (("CLAUDE.md", ["CLAUDE.md", ".claude/CLAUDE.md"]), ("AGENTS.md", ["AGENTS.md"])):
            starts = [folder / s for s in starts if (folder / s).is_file()]
            if not starts:
                continue
            seen = loaded_by[name] = {}
            for s in starts:
                load(s, root, seen)
            if folder == root:
                for p in always_on_rules(root):
                    load(p, root, seen)
            found += 1
            lines, words = (sum(v[i] for v in seen.values()) for i in (0, 1))
            label = (folder / name).relative_to(root).as_posix()
            size = f"{lines} lines, {words} words (limits: {args.max_lines} lines, {args.max_words} words)"
            if lines <= args.max_lines and words <= args.max_words:
                print(f"rules file OK: {label}: {size}")
                continue
            too_long = True
            print(f"RULES FILE TOO LONG: {label}: {size}")
            for p, (n, w) in sorted(seen.items(), key=lambda kv: -kv[1][0]):
                print(f"  {n:5d} lines {w:6d} words  {p.relative_to(root).as_posix()}")
        if len(loaded_by) == 2 and (folder / "AGENTS.md").resolve() not in loaded_by["CLAUDE.md"]:
            where = folder.relative_to(root).as_posix()
            print(f"warning: {where}: CLAUDE.md does not import AGENTS.md, so by default Claude Code never "
                  "reads AGENTS.md. Add the line @AGENTS.md to the top of CLAUDE.md.")
    if too_long:
        print("\nWHY: every session pays for these lines, and agents follow long files less reliably."
              "\nFIX: use the slop-to-check skill, 'Shorten a rules file'. It sorts each rule into: make it a "
              "check, move it to docs, keep, or delete.\nSplitting the file with @imports does not help: imports load too.")
        return 1
    if not found:
        print("rules file check: no CLAUDE.md or AGENTS.md found, nothing to check")
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""Mutation check: do the new/changed tests actually test the change?

Agents write tests that pass before the fix. This gate:
  1. finds test files changed between base...HEAD;
  2. runs TEST_CMD at HEAD (must pass);
  3. copies those test files onto a pristine worktree at the merge-base and runs TEST_CMD;
  4. fails if they STILL pass there — proof they don't exercise the change.

Usage:
  mutation_check.py --base origin/main --test-cmd "flutter test"

TEST_CMD runs with cwd = repo root for HEAD, and cwd = the worktree root for base.
If the test command needs setup (pub get, cmake), include it:
  --test-cmd "bash -c 'cd app && flutter pub get >/dev/null && flutter test'"
Use --test-glob to name only the tests TEST_CMD runs. Otherwise a changed test that TEST_CMD
never runs (e.g. a C++ test when TEST_CMD is "flutter test") makes the gate fail wrongly.

Limits: TEST_CMD is judged as a whole, so one good new test can hide a hollow one next to it,
and a base commit whose tests are already broken looks like a pass.
Exit 0 = tests are meaningful (or nothing to check); 1 = gate failed.
"""
import argparse
import glob
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

DEFAULT_TEST_GLOBS = [
    "**/test/**", "**/tests/**", "**/*_test.*", "**/test_*.*", "**/*.test.*", "**/*.spec.*",
]


def git(cwd, *args, check=False):
    return subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True, check=check)


IGNORE_PARTS = {"__pycache__", ".git", "build", ".dart_tool", "node_modules", ".venv", "venv", ".gradle"}


def is_noise(path: str) -> bool:
    if any(part in IGNORE_PARTS for part in path.split("/")):
        return True
    return path.endswith((".pyc", ".pyo", ".class", ".o"))


def match_any(path: str, patterns) -> bool:
    path = path.lstrip("./")
    if is_noise(path):
        return False
    return any(fnmatch_match(path, p) for p in patterns)


def fnmatch_match(path: str, pattern: str) -> bool:
    # glob with ** support: '*' stays in one dir, '**' crosses dirs
    import re
    out, i = [], 0
    while i < len(pattern):
        c = pattern[i]
        if c == "*" and pattern[i : i + 2] == "**":
            out.append(".*")
            i += 2
            if i < len(pattern) and pattern[i] == "/":
                i += 1
                out[-1] = "(?:.*/)?"  # '**/' matches whole directories only
            continue
        if c == "*":
            out.append("[^/]*")
        elif c == "?":
            out.append("[^/]")
        else:
            out.append(re.escape(c))
        i += 1
    return re.match("^" + "".join(out) + "$", path) is not None


def run(cmd: str, cwd: Path, timeout: int):
    print(f"  $ (cd {cwd}) {cmd}")
    return subprocess.run(
        cmd, shell=True, cwd=cwd, capture_output=True, text=True, timeout=timeout
    )


def tail(text: str, n: int = 25) -> str:
    lines = text.strip().splitlines()
    return "\n".join(lines[-n:])


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--base", required=True)
    ap.add_argument("--test-cmd", required=True)
    ap.add_argument("--test-glob", action="append", default=[])
    ap.add_argument("--timeout", type=int, default=900)
    args = ap.parse_args()

    top = git(Path.cwd(), "rev-parse", "--show-toplevel")
    if top.returncode != 0:
        print("MUTATION CHECK: not a git repo", file=sys.stderr)
        return 1
    root = Path(top.stdout.strip())
    if git(root, "rev-parse", "--verify", args.base).returncode != 0:
        print(f"MUTATION CHECK: base ref not found: {args.base}", file=sys.stderr)
        return 1
    mb = git(root, "merge-base", args.base, "HEAD")
    if mb.returncode != 0:
        print(mb.stderr.strip(), file=sys.stderr)
        return 1
    merge_base = mb.stdout.strip()

    diff = git(root, "diff", "--name-only", f"{args.base}...HEAD")
    changed = [l.strip() for l in diff.stdout.splitlines() if l.strip()]
    patterns = args.test_glob or DEFAULT_TEST_GLOBS
    test_files = [p for p in changed if match_any(p, patterns) and (root / p).is_file()]
    if not test_files:
        print("mutation check: no test files changed — nothing to check")
        return 0
    source_files = [
        p for p in changed
        if not is_noise(p) and not p.endswith(".md") and not match_any(p, DEFAULT_TEST_GLOBS + patterns)
    ]
    if not source_files:
        print("mutation check: only tests/docs changed, no source change to remove — nothing to check")
        return 0

    print(f"mutation check: {len(test_files)} changed test file(s):")
    for p in test_files:
        print(f"  - {p}")

    print("1/2 running tests at HEAD (must pass)…")
    head_run = run(args.test_cmd, root, args.timeout)
    if head_run.returncode != 0:
        print("MUTATION CHECK FAILED: tests do not pass at HEAD — fix that first.")
        print(tail(head_run.stdout + "\n" + head_run.stderr))
        return 1

    tmp = Path(tempfile.mkdtemp(prefix="mutation-check-"))
    wt = tmp / "wt"
    try:
        add = git(root, "worktree", "add", "--detach", str(wt), merge_base)
        if add.returncode != 0:
            print("MUTATION CHECK: could not create worktree:\n" + add.stderr, file=sys.stderr)
            return 1
        for p in test_files:
            dest = wt / p
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(root / p, dest)
        print(f"2/2 running the same tests on base ({merge_base[:8]}) with the source change removed…")
        base_run = run(args.test_cmd, wt, args.timeout)
    finally:
        git(root, "worktree", "remove", "--force", str(wt))
        shutil.rmtree(tmp, ignore_errors=True)

    if base_run.returncode == 0:
        print(
            "MUTATION CHECK FAILED: the new/changed tests still pass on base code — "
            "they do not test this change.\n"
            "FIX: make each new test fail without the change (assert the new behaviour, reproduce "
            "the bug). A test that passes before the fix proves nothing."
        )
        return 1
    print("mutation check OK: new tests fail on base code — they exercise the change")
    return 0


if __name__ == "__main__":
    sys.exit(main())

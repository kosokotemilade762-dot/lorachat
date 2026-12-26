#!/usr/bin/env python3
"""Keep pull requests small and atomic: one vertical slice per PR.

Usage: check_pr_size.py --base <ref> [--max-files 20] [--max-lines 800] [--allow]
Counts changed files and added+deleted lines between merge-base(base, HEAD) and HEAD,
excluding lockfiles and generated code. Exit 0 if within limits, 1 if over.
"""
import argparse
import fnmatch
import subprocess
import sys

DEFAULT_EXCLUDE = [
    "pubspec.lock", "package-lock.json", "yarn.lock", "poetry.lock", "Cargo.lock",
    "*.g.dart", "*.freezed.dart", "*.mocks.dart", "*.pb.go", "generated/**", "**/generated/**",
]


def git(*args):
    return subprocess.run(["git", *args], capture_output=True, text=True, check=False)


def excluded(path: str, patterns) -> bool:
    name = path.rsplit("/", 1)[-1]
    return any(fnmatch.fnmatch(path, p) or fnmatch.fnmatch(name, p) for p in patterns)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--base", required=True, help="base ref, e.g. origin/main or a commit")
    ap.add_argument("--max-files", type=int, default=20)
    ap.add_argument("--max-lines", type=int, default=800)
    ap.add_argument("--exclude", action="append", default=[])
    ap.add_argument("--allow", action="store_true", help="override: allow a large PR")
    args = ap.parse_args()

    if git("rev-parse", "--verify", args.base).returncode != 0:
        print(f"PR SIZE: base ref not found: {args.base}", file=sys.stderr)
        return 1
    out = git("diff", "--numstat", f"{args.base}...HEAD")
    if out.returncode != 0:
        print(out.stderr.strip(), file=sys.stderr)
        return 1

    patterns = DEFAULT_EXCLUDE + args.exclude
    rows, total_lines = [], 0
    for line in out.stdout.splitlines():
        parts = line.split("\t")
        if len(parts) < 3:
            continue
        add, dele, path = parts[0], parts[1], parts[2]
        if excluded(path, patterns):
            continue
        changed = (int(add) if add.isdigit() else 0) + (int(dele) if dele.isdigit() else 0)
        total_lines += changed
        rows.append((changed, path))

    files = len(rows)
    if args.allow:
        print(f"PR size allowed by override: {files} files, {total_lines} lines")
        return 0
    if files > args.max_files or total_lines > args.max_lines:
        print(
            f"PR SIZE FAILED: {files} files / {total_lines} changed lines "
            f"(limits: {args.max_files} files, {args.max_lines} lines)"
        )
        print("\nLargest files:")
        for changed, path in sorted(rows, reverse=True)[:8]:
            print(f"  {changed:5d}  {path}")
        print(
            "\nFIX: split into slices from docs/design/<feature>.md — one slice per PR. "
            "If this PR is genuinely one atomic change, add the label 'large-pr' (CI) or set ALLOW_LARGE_PR=1 (local) "
            "and say why in the PR description."
        )
        return 1
    print(f"PR size OK: {files} files, {total_lines} changed lines")
    return 0


if __name__ == "__main__":
    sys.exit(main())

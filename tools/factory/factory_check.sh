#!/usr/bin/env bash
# One command that runs the deterministic gates. Run locally before a PR; CI runs it too.
#
#   bash tools/factory/factory_check.sh                 # boundaries, rules file (+ project offline check)
#   BASE_REF=origin/main TEST_CMD='flutter test' \
#     bash tools/factory/factory_check.sh               # + PR size + mutation check
#
# Optional: TEST_GLOB='app/test/**'  only the tests TEST_CMD runs (comma-separated)
#           RULES_MAX_LINES=150      limit for CLAUDE.md / AGENTS.md
#           ALLOW_LARGE_PR=1         skip the size limit (say why in the PR)
#
# TEST_CMD runs from the repo root for HEAD and for the base worktree; include any setup
# it needs (e.g. "bash -c 'cd app && flutter pub get >/dev/null && flutter test'").
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"
fail=0
step() { echo; echo "── $* ─────────────────────────────────────────"; }

step "Boundary rules (tools/factory/boundaries.config)"
if [ -f tools/factory/boundaries.config ]; then
  python3 tools/factory/check_boundaries.py --config tools/factory/boundaries.config || fail=1
else
  echo "FAILED: tools/factory/boundaries.config not found (the kit installs one)"; fail=1
fi

step "Rules file length (CLAUDE.md / AGENTS.md)"
python3 tools/factory/check_rules_file.py --max-lines "${RULES_MAX_LINES:-150}" || fail=1

if [ -f tools/check_offline.sh ]; then
  step "Project offline check (tools/check_offline.sh)"
  bash tools/check_offline.sh ${MERGED_MANIFEST:-} || fail=1
fi

if [ -n "${BASE_REF:-}" ]; then
  size_args=""; [ "${ALLOW_LARGE_PR:-}" = "1" ] && size_args="--allow"
  step "PR size vs $BASE_REF"
  python3 tools/factory/check_pr_size.py --base "$BASE_REF" $size_args || fail=1

  if [ -n "${TEST_CMD:-}" ]; then
    glob_args=()
    if [ -n "${TEST_GLOB:-}" ]; then
      IFS=',' read -ra globs <<< "$TEST_GLOB"
      for g in "${globs[@]}"; do glob_args+=(--test-glob "$g"); done
    fi
    step "Mutation check: changed tests must fail on base code"
    python3 tools/factory/mutation_check.py --base "$BASE_REF" --test-cmd "$TEST_CMD" "${glob_args[@]+"${glob_args[@]}"}" || fail=1
  else
    echo "skip mutation check: TEST_CMD is not set"
  fi
else
  echo
  echo "note: BASE_REF not set — PR size and mutation check skipped (CI sets them)."
fi

echo
if [ "$fail" -eq 0 ]; then echo "FACTORY CHECK OK"; else echo "FACTORY CHECK FAILED"; fi
exit "$fail"

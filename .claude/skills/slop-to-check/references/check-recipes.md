# Check recipes — starting points

Read the project first (`scripts/detect_stack.py`). Use the row that matches the installed tooling; treat these as templates to adapt, not text to paste blindly.

**Every recipe must carry a failure message with: what, why, what to do instead.**

---

## 1. Forbidden import / layer boundary

**Repo has this kit installed — one line in `tools/factory/boundaries.config`:**

```
forbid import package:flutter/ in app/lib/protocol/**/*.dart :: protocol/ stays pure Dart. Keep UI code in lib/ui.
```

`import` only looks at import lines. To ban a class or call used in the body, use `forbid text`.
Prove it with `python3 tools/factory/check_boundaries.py` on a planted bad line, then remove the line.

**Dart / Flutter:** turn on an existing lint in `analysis_options.yaml` and set it to `error` under
`analyzer: errors:`. For value or behaviour mistakes, add a test under `test/` for `flutter test`.

**ESLint (flat config) — `no-restricted-imports`:**

```js
export default [{
  rules: {
    'no-restricted-imports': ['error', {
      patterns: [{
        group: ['**/electron-main/*', 'electron-main'],
        message: 'Page code must not import backstage code — it causes long tasks and lag. Use renderer/bridge.ts instead.',
      }],
    }],
  },
}];
```

**Ruff — `flake8-tidy-imports` banned-api (Python):**

```toml
[tool.ruff.lint]
select = ["TID"]

[tool.ruff.lint.flake8-tidy-imports.banned-api]
"myapp.legacy.db".msg = "Use myapp.db.session. Direct access bypasses migrations and pooling."
```

**Architecture layers (Python):** `import-linter` contracts (e.g. `layers` or `forbidden`). `pip install import-linter`, declare in `pyproject.toml` under `[tool.importlinter]`, run `lint-imports`. Use when the boundary is between packages, not one module.

**No linter? A test using only the stdlib (Python):**

```python
# tests/test_boundaries.py
import ast, pathlib

def test_renderer_does_not_import_main():
    root = pathlib.Path("src/renderer")
    offenders = []
    for path in root.rglob("*.py"):
        tree = ast.parse(path.read_text())
        for node in ast.walk(tree):
            if isinstance(node, ast.Import) and any(a.name.startswith("electron_main") for a in node.names):
                offenders.append(path)
            elif isinstance(node, ast.ImportFrom) and node.module and node.module.startswith("electron_main"):
                offenders.append(path)
    assert not offenders, (
        f"These page modules import backstage code (causes lag): {sorted(set(offenders))[:5]}. "
        "Import the typed bridge instead: from renderer.bridge import api."
    )
```

---

## 2. Forbidden API — a function or global people/agents overuse

**ESLint — `no-restricted-syntax` (works for any identifier):**

```js
'no-restricted-syntax': ['error', {
  selector: 'CallExpression[callee.name="setTimeout"]',
  message: 'Timers paper over architecture clashes and cause GC jank. Use the frame scheduler: import { onFrame } from "runtime/frames".',
}]
```

Also useful: `no-restricted-globals` (ban a bare global), and `no-restricted-properties` (ban `window.setTimeout`, `Object.assign`).

**Ruff — banned-api:** as in recipe 1 (put the function's module path in `"..."`).

**No linter? Stdlib test (Python), grep-style but AST-based:**

```python
def test_no_raw_timers_in_ui():
    hits = []
    for path in pathlib.Path("src/ui").rglob("*.py"):
        for i, line in enumerate(path.read_text().splitlines(), 1):
            if "time.sleep(" in line or "Timer(" in line:
                hits.append(f"{path}:{i}")
    assert not hits, f"Use scheduler.wait() instead of raw timers: {hits[:5]}"
```

**Banning a hook/feature in one language, allowing it in another** (the `useEffect` case): scope the rule with an ESLint `overrides` block or a per-directory config so framework internals keep the exception.

---

## 3. Wrong value / shape — use the real failing input

**Python / pytest — pin the exact case:**

```python
def test_carried_forward_rows_are_not_line_items():
    # invoice: $1650 gross, $350 deposit, $1300 due, subtotal carried across pages
    result = parse_invoice(SAMPLE_INVOICE_PDF)
    assert result.balance_due == 1300_00, result.balance_due
    assert all(row.kind != "item" for row in result.rows if row.label == "carried forward"), \
        "Carried-forward rows are running totals, not purchases — store them as subtotals."
```

Rules: keep the real file as a fixture (never synthesize a clean example); assert the *decided* value, not the current parser's output; one test per failure mode; name the test after the mistake, not the function.

**JS/TS — zod schema** at the boundary where untrusted input enters:

```ts
const Invoice = z.object({ date: z.string().regex(/^\d{4}-\d{2}-\d{2}$/), po: z.string().min(1), totalMinor: z.number().int() });
```

A schema is the right pick when *any* malformed value should be stopped, and a test is right when *one known* value must be handled correctly. Add both only if the mistake happened twice.

**Ambiguity (03/11/2026):** ask the user for their rule once, e.g. "your suppliers use day-first; if it's ever ambiguous, ask a person and flag it". Encode that decision in a test with the ambiguous sample from the real supplier.

---

## 4. Missing guard — assert the safe response

```python
# Flask test client
def test_cross_site_post_without_token_is_rejected(client):
    client.post("/login", data={"email": "admin@example.com", "password": "..."})
    r = client.post("/admin/customers/create", data={"name": "x"}, headers={"Origin": "https://evil.example"})
    assert r.status_code in (400, 403), "A form POST without the session CSRF token must be refused (status 400/403)."

def test_login_locks_out_after_five_bad_passwords(client):
    for _ in range(5):
        client.post("/login", data={"email": "a@b.c", "password": "wrong"})
    r = client.post("/login", data={"email": "a@b.c", "password": "wrong"})
    assert r.status_code == 429 or "locked" in r.get_data(as_text=True).lower(), \
        "Login must lock out after 5 bad tries — other sites would hammer it forever."
```

For defences the framework adds globally (security headers, framework choice), assert on a real response's headers rather than on config text:

```python
def test_security_headers_present(client):
    h = client.get("/").headers
    for name in ("Content-Security-Policy", "X-Frame-Options"):
        assert name in h, f"Responses must set {name} so other sites can't embed or hijack the app."
```

---

## 5. Regression — replay the exact sequence

```python
@pytest.mark.parametrize("run", [1, 2])
def test_rerun_does_not_duplicate_exceptions(run, app):
    run_reconcile(app, RUN_DATE)
    n = count_exceptions(app)
    run_reconcile(app, RUN_DATE)
    assert count_exceptions(app) == n, "Scheduled reruns must not duplicate exception rows."
```

Pin the sequence, not the internals: call the command/route the user actually ran.

---

## 6. Runtime checks — when a linter can't see it

Applies to flicker, jank, wrong screens, broken flows. Build a small script that drives the real product and asserts an outcome.

- **Web:** the project's Playwright or Cypress if present; otherwise a tiny Playwright script. Assert DOM state, console errors, or a screenshot hash. Prefer a **custom CLI** (one command like `scripts/check-chat-open`) that the script calls — reusable, token-cheap, and itself testable.
- **Feature map first:** before any runtime check, write down the user-visible names ("Left sidebar → New chat button") in a `features.md` next to the check so the agent and the user share vocabulary.
- **Timing-sensitive** (jank/flicker): measure and threshold, do not eyeball. E.g. record the event loop gap or count long tasks with the browser Performance API, fail if any gap exceeds X ms.
- **Formal / property tools** (TLA+, Lean, Hypothesis/fast-check): they exist, they are cheap now, and they are a *third* option when the case is "some sequence of actions breaks this". Only reach for them when a plain test can't cover the space.
- **Proof for the user:** include the recording or screenshot in the reply. "Here is the run where it passed and the one where it failed" beats a paragraph.

---

## 7. When a check isn't possible (yet)

You may only be able to reach *proximate* checks for "the code is ugly" or "the design is wrong". Acceptable fallbacks, in order: a behaviour test covering the symptom → a structural check on the invariant you actually care about (file length, dependency direction, module count) → a runtime assertion → and only then a silent prose rule, labelled as such to the user ("this one is still a note, not a check — here's why").

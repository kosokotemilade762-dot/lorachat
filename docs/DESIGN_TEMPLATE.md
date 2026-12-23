# <Feature name>

<!-- Copy to docs/design/<feature>.md. Fill Part 1 with the user in plain words before Parts 2 and 3.
     For a small feature, delete the rows and sections that don't apply. -->

Status: draft | approved · Approved by: <name> · Date: <yyyy-mm-dd>

## Part 1. The plain-language page (one page at most)

- **Problem:** <who hurts, when, and what they do today>
- **What it does:** <a short release note, written before building>
- **Success, one number:** <e.g. "DM delivered within 10 s in at least 95% of 20 trials">
- **Must do:** <...>
- **Must never do / out of scope:** <...>
- **What the user sees:** <empty, loading, normal and error states>
- **Done when:**
  - A1: <Given ... when ... then ...>
  - A2: <...>

## Part 2. The pieces

| Component (file/dir) | Job | May talk to | Must not talk to |
|---|---|---|---|
| <...> | <...> | <...> | <...> |

Main path: <user does X → screen calls Y → store Z → ...>

Contracts that must not break: <wire format, schema, API, message ids>

| If this fails | User sees | Recovery |
|---|---|---|
| <...> | <...> | <...> |

## Part 3. The build

**File map.** Nothing outside it without asking.

| Path | New/Change | Job |
|---|---|---|
| <...> | new | <...> |

**Types and signatures.** No bodies.

```
<types and signatures>
```

**Call path.**

```
<Screen.onTap>
  → <Service.send()>
    → <Store.append()>      // state change
    → <Link.sendFrame()>    // IO
```

**Tests.**

| Test file | Name | Proves | Kind |
|---|---|---|---|
| <...> | <...> | A1 | unit / UI / golden / sim |

**Uncertain choices.** Answer these before code.

| # | Choice | Option A | Option B | Recommendation | Decision |
|---|---|---|---|---|---|
| U1 | <...> | <...> | <...> | <...> | <user> |

**Slices.** One PR each. Each one runs and is verified.

- [ ] S1: <thinnest path through every layer, stubs allowed>
- [ ] S2: <real data path>

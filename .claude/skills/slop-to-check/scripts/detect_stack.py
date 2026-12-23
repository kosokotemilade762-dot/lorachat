#!/usr/bin/env python3
"""Print what tooling a project already has, so a check extends it instead of adding frameworks."""
from __future__ import annotations

import json
import sys
from pathlib import Path

MARKERS = {
    "package.json": "Node / JavaScript or TypeScript",
    "tsconfig.json": "TypeScript",
    "pyproject.toml": "Python",
    "requirements.txt": "Python",
    "setup.py": "Python",
    "setup.cfg": "Python",
    "go.mod": "Go",
    "Cargo.toml": "Rust",
    "Gemfile": "Ruby",
    "pom.xml": "Java (Maven)",
    "build.gradle": "Java/Kotlin (Gradle)",
    "composer.json": "PHP",
    "pubspec.yaml": "Dart / Flutter",
    "platformio.ini": "PlatformIO firmware",
    "CMakeLists.txt": "C / C++ (CMake)",
    "Makefile": "Make",
    ".pre-commit-config.yaml": "pre-commit",
}

LINTERS = [
    "eslint.config.js", "eslint.config.mjs", "eslint.config.cjs", "eslint.config.ts",
    ".eslintrc", ".eslintrc.js", ".eslintrc.cjs", ".eslintrc.json", ".eslintrc.yml",
    "biome.json", "biome.jsonc",
    "ruff.toml", ".ruff.toml", ".flake8", "mypy.ini", "pylintrc", ".pylintrc",
    "analysis_options.yaml", ".clang-tidy", "tools/factory/boundaries.config",
    ".golangci.yml", ".golangci.yaml", ".rubocop.yml",
    ".dependency-cruiser.js", ".dependency-cruiser.cjs", ".importlinter",
]

TESTERS = [
    "pytest.ini", "tox.ini", "conftest.py",
    "vitest.config.ts", "vitest.config.js", "jest.config.js", "jest.config.ts", "jest.config.mjs",
    "playwright.config.ts", "playwright.config.js", "cypress.config.ts", "cypress.config.js",
]

SKIP_DIRS = {"node_modules", "build", "dist", "venv", "vendor", "target"}

TEST_DIRS = ["tests", "test", "__tests__", "spec", "e2e", "src/__tests__"]


def read_json(path: Path) -> dict:
    try:
        return json.loads(path.read_text())
    except Exception:
        return {}


def toml_sections(path: Path) -> set[str]:
    try:
        text = path.read_text()
    except Exception:
        return set()
    out = set()
    for line in text.splitlines():
        line = line.strip()
        if line.startswith("[") and line.endswith("]"):
            out.add(line.strip("[]").strip())
    return out


def has_dep(pkg: dict, names: set[str]) -> list[str]:
    found = []
    for key in ("dependencies", "devDependencies", "peerDependencies"):
        for dep in (pkg.get(key) or {}):
            if dep in names:
                found.append(dep)
    return sorted(set(found))


def main() -> int:
    top = Path(sys.argv[1] if len(sys.argv) > 1 else ".").expanduser().resolve()
    if not top.is_dir():
        print(f"Not a directory: {top}")
        return 2
    report(top)
    # Many repos keep each part in its own folder (app/, firmware/), so look one level down too.
    for sub in sorted(p for p in top.iterdir() if p.is_dir()):
        if sub.name.startswith(".") or sub.name in SKIP_DIRS:
            continue
        if any((sub / name).exists() for name in MARKERS):
            print("\n" + "-" * 60)
            report(sub)

    skill_dir = Path(__file__).resolve().parent.parent
    if (skill_dir / "references" / "check-recipes.md").exists():
        print("\nNext: pick a recipe from references/check-recipes.md matching the installed tooling.")
    return 0


def report(root: Path) -> None:

    print(f"Project: {root}\n")

    print("Languages / package manifests:")
    langs = [(name, label) for name, label in MARKERS.items() if (root / name).exists()]
    if not langs:
        print("  (none found at the top level)")
    for name, label in langs:
        print(f"  {name:<26} {label}")

    lint_files = [f for f in LINTERS if (root / f).exists()]
    print("\nLint / static-analysis config:")
    for f in lint_files:
        print(f"  {f}")

    pyproject = root / "pyproject.toml"
    if pyproject.exists():
        secs = toml_sections(pyproject)
        for want, label in (("tool.ruff", "ruff (lint/format)"), ("tool.mypy", "mypy (types)"),
                            ("tool.pytest.ini_options", "pytest (tests)"), ("tool.importlinter", "import-linter (boundaries)")):
            if any(s == want or s.startswith(want + ".") for s in secs):
                print(f"  pyproject.toml already configures: {label}")

    tester_files = [f for f in TESTERS if (root / f).exists()]
    print("\nTest runners / test config:")
    for f in tester_files:
        print(f"  {f}")

    pkg_path = root / "package.json"
    if pkg_path.exists():
        pkg = read_json(pkg_path)
        deps = has_dep(pkg, {
            "eslint", "typescript-eslint", "@typescript-eslint/eslint-plugin", "biome", "prettier",
            "vitest", "jest", "mocha", "@playwright/test", "playwright", "cypress", "@testing-library/react",
            "zod", "yup", "ajv", "dependency-cruiser", "pre-commit",
        })
        if deps:
            print("\nInstalled JS tooling of interest: " + ", ".join(deps))
        scripts = pkg.get("scripts") or {}
        if scripts:
            print("\npackage.json scripts (the commands to extend):")
            for name in sorted(scripts):
                cmd = str(scripts[name])
                if len(cmd) > 70:
                    cmd = cmd[:67] + "..."
                print(f"  {name:<14} {cmd}")
        module_type = 'ESM ("type": "module")' if pkg.get("type") == "module" else 'CommonJS (no "type": "module")'
        print(f"\nJS module type: {module_type}")

    py_deps: list[str] = []
    for fname in ("requirements.txt", "requirements-dev.txt", "requirements_dev.txt"):
        f = root / fname
        if f.exists():
            text = f.read_text().lower()
            for name in ("ruff", "flake8", "pylint", "mypy", "pytest", "import-linter", "bandit", "hypothesis"):
                if name in text:
                    py_deps.append(f"{name} ({fname})")
    if pyproject.exists():
        low = pyproject.read_text().lower()
        for name in ("ruff", "flake8", "pylint", "mypy", "pytest", "import-linter", "hypothesis"):
            if name in low and not any(d.startswith(name + " ") for d in py_deps):
                py_deps.append(f"{name} (pyproject.toml)")
    if py_deps:
        print("\nPython tooling of interest: " + ", ".join(sorted(set(py_deps))))

    tdirs = [d for d in TEST_DIRS if (root / d).is_dir()]
    print("\nExisting test directories:" + ((" " + ", ".join(tdirs)) if tdirs else " (none found)"))


if __name__ == "__main__":
    raise SystemExit(main())

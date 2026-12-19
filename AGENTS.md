# Repository Guidelines

## Project Structure & Module Organization
- Source: `src/` (VM in `src/vm/`, standard library in `src/library/`, helpers in `src/helpers/`).
- Entry point: `src/arturo.nim`.
- Tests live in `tests/`. See Testing Guidelines for placement and runners.
- Tools & scripts: `tools/` (test runner, docs, benchmarking).
- Binaries: `bin/` (created on build). Docs and examples live in `docs/` and `examples/`.

## Build, Test, and Development Commands
- `./build.nims` — Build the Arturo binary to `bin/arturo` (native, without UI).
- `./build.nims --ui` — Build with UI (webview, dialogs, clipboard).
- `./build.nims --web` — Build a JS/Web target.
- `./build.nims --install` — Install to `~/.arturo/bin`.
- `./build.nims test` — Run the native Unitt suite with the local Arturo build when present.
- `./build.nims test --web` — Run the Web output tests and Rosetta examples with the existing JS build.
- `./build.nims docs` — Generate developer docs under `dev-docs/`.
- Example: `./build.nims --who dev --log --ui` for a verbose dev build.

## Coding Style & Naming Conventions
- Language: Nim. Indent with 4 spaces; keep lines readable.
- Modules/files: lowercase (e.g., `parse.nim`, `exec.nim`).
- Types/consts: `PascalCase` (export with `*` when public).
- Procs/vars: `camelCase` (export with `*`).
- Prefer existing patterns in `src/vm/` and `src/library/`. No trailing whitespace; keep imports minimal.

## Testing Guidelines

### Where tests go

- Standard-library tests go in `tests/unitt/lib/<module>/<function-or-constant>.spec.art`. When that suite grows too large for one file, split it into `tests/unitt/lib/<module>/<function-or-constant>/<topic-or-type-or-attribute>.spec.art`. Extend the relevant file when one already exists.
- Language behavior goes in `tests/unitt/language/<topic>/`. Use the existing `tests/unitt/regression/pr-<number>-<topic>.spec.art` convention for PR-specific reproductions.
- Put new fixture scripts in a nearby `fixture/` directory and give them plain `.art` filenames so Unitt skips them during discovery. Shared Unitt helpers live in `tests/unitt/commons/functions.art`.
- Web output tests pair an `.art` script with a same-name `.res` file in `tests/errors/` or `tests/web/`. Integration tests in `tests/databases/` require external services.

### How to run tests

- Run Unitt from the repository root with the Arturo build under test first on `PATH`. CI installs Unitt 4.0.0 with `arturo -p install unitt 4.0.0`. The repository's `config.art` configures discovery under `tests/unitt/` with the `.spec.art` suffix.
- Set `UNITT_SNAPSHOT_DIR=tests/unitt` when invoking Unitt directly from the repository root. Run all suites with `unitt --output failures` or one file with `unitt --file <suite> --output failures`.
- Diagnostic output and bytecode tests use the Snapshot package. Install it with `arturo -p install snapshot 1.0.0`. To refresh a suite's baselines, run `snapshot update --file <suite>` with the same `UNITT_SNAPSHOT_DIR` setting and review the changes in the `snapshots/` directory beside the suite.
- Run `arturo tools/tester.art` for the native Rosetta examples with the Arturo examples repository at `../examples`. The Web test command also uses that checkout and defaults to `bin/arturo.js`. Set `ARTURO_JS` to use a different build.
- Keep tests deterministic. Follow nearby suites for temporary files and feature checks. Tests that require network access use the `ARTURO_TEST_NETWORK=1` opt-in.

## Commit & Pull Request Guidelines
- Commits: imperative mood, concise subject; reference issues (e.g., `Fixes #123`). Group related changes; include tests/docs when applicable.
- PRs: follow `.github/pull_request_template.md`. Provide a clear description, scope (type checkboxes), linked issues, and screenshots/logs when relevant.
- Requirements: green CI across platforms, tests updated, no unrelated refactors. Branch from `master`.

## Security & Configuration Tips
- Prereqs: Nim toolchain and a C/C++ compiler. Only UI builds depend on system libs (e.g., WebKit on Linux).
- Use `--log` when troubleshooting builds.

# PLAN — PR 1: fixes that break new projects (#3, #6, #7, #8, #9, #11, #12, #14, #25)

Issues from the DMX-Studio rebuild and the homelab adoption, checked against `main` (`e913322`) in
generated projects. Each item states why the rule exists, so a fix keeps the rule. What this PR
does not change: what the hooks allow (PR 2), defaults that switch a check off, and anything an
agent writes into `project.config`.

## Rules for the build

The rules of `AGENTS.md` hold: verified versions only, a failing and a passing case per change,
the writing rule for all text, no AI watermark in commits, PR text or comments. Commit messages pass
`scripts/check commit-msg`; one commit per issue. New `TODO.md` rows use `STD-?`.

## 1. #8 — `scripts/check hooks` is red with `feature_level=agentic`

Reproduced: `[sed|python|jq][dev] git switch -c feat/APP-2-x (exit 0, want 2)`. The hook is right;
the case list assumes the default levels.

- `template/tests/hooks/cases.tsv` becomes `cases.tsv.jinja`: rows that depend on
  `feature_level`, `bug_level`, `release_level` or `update_level` render per answer (blocked on an
  ai-assist level, allowed on an agentic one).
- `tests/template-tests.sh`: a matrix that renders every combination of the four levels (16) with
  `stack=none` and runs `scripts/check hooks` in each. The update test keeps passing (the file is a
  standard file; check the fresh-render comparison).

## 2. #3 — vendored opengrep rules trip push protection on the first push

Reproduced: `.opengrep/rules/open/generic/secrets/security/detected-slack-webhook.yaml` line 5 holds
Slack's documented placeholder URL; `.gitignore` does not exclude the folder. The pin
`OPENGREP_RULES_COMMIT` is the reviewed change; the folder is a download.

- Template `.gitignore`: `.opengrep/rules/open/`.
- Check after a fresh clone of a generated project: `scripts/setup` vendors the rules,
  `scripts/check sast` and `canary` find them, `scripts/post-update` still works, CI `checks.yml`
  runs setup before `sast` and `canary` (fix the jobs that do not).
- Migration or upgrade note: a project that committed the folder removes it from git
  (`git rm -r --cached .opengrep/rules/open`); CHANGELOG Upgrade notes.

## 3. #14 — Python test count is 0 when the project's pytest `addopts` has `-q`

Reproduced: `addopts = "-ra -q"` plus the profile's `-q` gives `-qq`, which prints
`tests/unit/test_a.py: 2` instead of `path::test` lines; `test-count` reports 0.

The issue's fix (`-o addopts=''`) is rejected: it also drops options the project needs to collect
(`--import-mode`, `-p plugin`, `--rootdir`), so the count can be wrong without anyone noticing.

- `TEST_LIST_CMD` and `SAFETY_TEST_LIST_CMD` keep the project's options and count both output
  forms: one line per `path::test`, or the sum of `path: N` lines. Check what `-qqq` prints too.
- Tests: `addopts` without `-q`, with `-q`, with `-qq`, and with `--import-mode=importlib`; the
  count equals the real number of tests in each.

## 4. #25 — format and lint hooks run the stack's tools on any file

Reproduced: `format-file.sh` and `lint-file.sh` skip paths, never file types; a `Dockerfile` in a
Python project goes through ruff.

- Per profile `FORMAT_FILE_GLOB` / `LINT_FILE_GLOB` in `check.config` (Python `*.py *.pyi`, Node
  `*.ts *.tsx *.js *.jsx *.mjs *.cjs`, Rust `*.rs`, .NET `*.cs`, Flutter `*.dart`); the hooks run
  the command only on matching files. A project can widen it in `project.config`.
- The writing check (Vale) keeps running on Markdown and on comments of the languages it reads.
- Hook tests: a `Dockerfile` and a `.yml` file in a Python project get no ruff run; a `.py` file
  still does.

## 5. #12 — `scripts/setup` exits 2 on a Python project without `uv.lock`

Reproduced: exit 2 at `uv sync --frozen`. The lockfile requirement stays (`lockfiles` gate: without
a lockfile the dependency scan sees nothing).

- `scripts/setup` installs every tool, then runs `INSTALL_CMD`; when the stack's lockfile is
  missing it skips the install with a clear warning ("no uv.lock: run `uv lock` and commit it; the
  `lockfiles` gate fails until then") and exits 0. Other `INSTALL_CMD` failures still fail setup.
- `docs/adopting.md`: commit the lockfile first; dev tools in `[dependency-groups]` (or an extra
  pulled into a group), since `uv run` does not install optional extras.
- Test: setup on a Python project without `uv.lock` exits 0 with the warning; `scripts/check deps`
  still fails on the missing lockfile.

## 6. #9 — `fastapi-input-to-dangerous-sink` matches any `.execute()`

Reproduced in the rule: the sink is `$CONN.execute($SINK, ...)` with any receiver and any
argument.

The issue's fix (receiver names such as `session|conn|db`) is rejected: it misses `s.execute(...)`
or `repo.db.execute(...)`. The risk is a query built from input.

- The SQL sink matches `.execute()` whose first argument is a built string: f-string, `+`, `%`,
  `.format(...)`, or `text(...)` around one of those. Parameterised queries and ORM statements are
  safe and do not match; other sinks of the rule stay as they are.
- Security canary (`tests/security-canary/python/`): the planted SQL injection is still found; a
  new case, a non-database `pipeline.execute(run.id, ...)` and a parameterised
  `session.execute(text("... :id"), {"id": item_id})`, is not. Update `stacks/python/rules` too if
  it holds a copy.

## 7. #11 — the Stop hook exceeds its 600 s timeout on a slow suite

The default `STOP_STAGES="fast test build"` stays: an agent does not end a turn with failing tests.

- `.claude/hooks/run-checks.sh` runs the stages under its own limit (`STOP_TIMEOUT`, default 540 s,
  below the hook timeout). When the limit hits, it says so: "the stages took longer than the Stop
  hook allows; a person sets `STOP_STAGES=fast` in `project.config` and CI runs `test`", and does
  not report it as a failing check.
- `docs/process/stack-layer.md` and `docs/adopting.md`: when to set `STOP_STAGES=fast` (a person
  decides; it is a `project.config` line).
- Test: a slow stage with a short `STOP_TIMEOUT` gives the message.

## 8. #7 and #6 — README "After creating"

- #7: step 4 states the order and who runs it: a person pushes `git push -u origin dev && git push
  origin dev:main`, then runs `scripts/repo-settings apply` (rulesets without bypass; after it
  neither branch takes a direct push). The first push on a public repository: see #3.
- #6 (works as designed): the very first commit of a new repository passes the branch check. One
  line: a repository that already has a commit (for example one created on GitHub with a README)
  makes that first commit with `ALLOW_BRANCH=1` once. Also in the generated project's README and
  `docs/process/workflow.md` if they repeat the step.

## 9. Finish

- `scripts/lint`, `scripts/check docs`, `tests/template-tests.sh`, `tests/update-tests.sh`, all with
  `CI=true GITHUB_HEAD_REF=ccr-x GITHUB_BASE_REF=main` exported; zizmor on the workflows.
- `CHANGELOG.md`: a `## v0.3.1 (unreleased)` section with Fixed and Upgrade notes (the #3 step).
- `TODO.md`: one `STD-?` row per issue.
- PR body: the verdict per issue in one line, and `Closes #3, #6, #7, #8, #9, #11, #12, #14, #25`.

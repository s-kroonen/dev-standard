# PLAN — PR 2: guardrail bypasses, false blocks, safe self-update (#29, #16, #4, #5, #15, #17)

Checked against `main` (v0.4.0) in a generated project on an agentic branch (`fix/TST-1-x`). Each
item keeps the rule it serves; where an issue's proposed fix loosens more than it should, the
verdict below decides. Order: #29 first (it unblocks every update), then the hooks.

A parallel branch, `feat/STD-99-agentic-levels`, touches `git-policy.sh(.jinja)`, `cases.tsv.jinja`,
`check.config`, `tests/template-tests.sh`, `CHANGELOG.md` and this file. Keep changes in those
files local to what an item needs, so the later merge stays small. Tags and releases stay a hard
block (a human action).

## Rules for the build

The rules of `AGENTS.md` hold: verified behaviour (run it), a failing and a passing case per
change (hook rules as rows in `template/tests/hooks/cases.tsv.jinja`, run with all three input
parsers), the writing rule, no AI watermark. One commit per item, scope `fix(STD-100)`; new
`TODO.md` rows use `STD-?`. Root guardrail files (`.guardrails` of this repository) are not edited by
the agent: the root copies of changed hooks and `settings.json` go into a patch file for a person
(see "Finish").

## 1. #29 — `scripts/update-standard` breaks when the update replaces it

Cause: bash reads a script in pieces; `copier update` writes the new `scripts/update-standard`
while the old one runs, and bash reads on at its old byte offset (v0.3.0 to v0.4.0: +7 bytes, syntax
error at line 132).

- The whole body of `template/scripts/update-standard` sits in `main() { ... }` with
  `main "$@"; exit $?` as the last line, so bash parses all of it before the first command. A
  comment says why. Check every other standard script that runs while Copier writes the project
  (`scripts/post-update`, `migrations/*.sh`) and do the same where it applies.
- CHANGELOG Upgrade notes (next release): for the jump from v0.4.0 or older, run the update from a
  copy: `cp scripts/update-standard "${TMPDIR:-/tmp}/update-standard" && bash
  "${TMPDIR:-/tmp}/update-standard" <KEY-n> --to vX.Y.Z`.
- `template/docs/process/updating.md`: recovery when an update stops after Copier finished
  (`_commit`, conflict markers, then `bash scripts/setup`, `scripts/check fast`, commit).
- `tests/update-tests.sh`: the synthetic hop changes `scripts/update-standard` with a longer line
  before the Copier call; the update finishes with its report. Proof: the v0.4.0 script on the same
  hop fails with a syntax error; run from a copy it passes.

## 2. #16 — environment variables that switch off the git hooks

Reproduced: `LEFTHOOK=0 git push`, `LEFTHOOK_EXCLUDE=tests git push`, `env LEFTHOOK=0 git push`,
`export LEFTHOOK=0; git push` and `HUSKY=0 git commit` pass `git-policy.sh`.

- Block, in front of or exported before a git command: `LEFTHOOK=`, `LEFTHOOK_EXCLUDE=`,
  `LEFTHOOK_CONFIG=` (points lefthook at another config), any other lefthook variable that skips or
  replaces hooks (check lefthook 2.2.3's docs), and `HUSKY=`. Forms: prefix, `env VAR=…`, `export`,
  `declare -x`, `set -a` before an assignment.
- Cases for each form, and allow cases (`LEFTHOOK_QUIET=…`, `LEFTHOOK_VERBOSE=…` if they only change
  output).

## 3. #4 — read-only commands blocked

Reproduced (a) and (b) on `main`; (c) depends on the branch; (d) is by design.

- (a) Bug: `sed -n 1,60p scripts/repo-settings` counts as `sed -i`, because `-[[:alnum:]]*i`
  matches `-setti…` inside the path. Match `-i` only as an option token (`-i`, `-i.bak`, `-ni`,
  `--in-place`, `--in-place=.bak`).
- (b) Bug: any `>` plus any guardrail path in the same command counts as a write. A redirect counts
  as a write only when its target is a guardrail path (`>`, `>>`, `&>`, `>|`, `tee [-a] <target>`).
  `cp`: the last path argument is the target; `mv`: source and target count; `rm`, `truncate`,
  `chmod`, `ln`, `install`, `dd of=`: their path arguments. Interpreter one-liners that name a
  guardrail path stay blocked (they can write anywhere).
- (c) `git config` read forms (`--get`, `--get-all`, `--get-regexp`, `--list`, `-l`,
  `--show-origin`, `--show-scope`) pass; writes of `core.hooksPath`, `-c core.*` and `GIT_CONFIG_*`
  stay blocked.
- (d) Not changed: text inside quotes is not treated as harmless, because `bash -c "…"`,
  `python3 -c "…"` and `sh -c` run quoted text. `AGENTS.md.jinja` and `CLAUDE.md` say: issue and PR
  text goes through `--body-file`, not a heredoc in the command.
- Cases: the four commands of the issue, each allowed or blocked as above, plus deny cases that must
  stay (`sed -i` on a guardrail, `printf … > check.config`, `tee check.config`, `cp x check.config`,
  `mv check.config /tmp/x`, `rm scripts/check`, `git config core.hooksPath /dev/null`).

## 4. #5 — Claude Code auto-memory

Rule: `~/.claude` holds settings, hooks and `CLAUDE.md`. Memory (`MEMORY.md`) is loaded into every new
session of the project, so a note is a channel for instructions; enforcement stays in hooks and CI,
so a note cannot switch a guardrail off.

- `protect-paths.sh` allows Write and Edit of Markdown files under
  `~/.claude/projects/<project>/memory/` for this project only. `<project>` is derived from the git
  repository (Claude Code docs, "memory"); find the exact derivation (path to folder name, Windows
  paths, `CLAUDE_CODE_PROJECT_DIR_NAME`) by testing or from the docs. If it cannot be derived
  reliably, allow `~/.claude/projects/*/memory/*.md` and say so in the report and the docs.
- Everything else under `~/.claude` stays blocked, including `memory/` files that are not Markdown
  and other projects' memory (when the derivation works). The sandbox `denyWrite` of `~/.claude`
  stays (it covers Bash only; memory is written with the Write tool).
- Cases: allow this project's `memory/note.md` and `MEMORY.md`; deny `settings.json`, `CLAUDE.md`,
  `hooks/x.sh`, `memory/x.sh`, another project's memory.

## 5. #15 — a script writes guardrail files

Reproduced: `python3 /tmp/w.py`, `bash ./gen.sh`, `make build` pass whatever they write. The command
text cannot show what a script writes; detection after the fact catches every route.

- New hook `.claude/hooks/guardrail-watch.sh`:
  - `SessionStart` and `UserPromptSubmit`: record the state (content hash) of every file that
    matches `.guardrails`, tracked or not, into a state file under `.git/` (for example
    `.git/dev-standard/guardrails.state`). A person's edits between two prompts become the new
    baseline.
  - `PostToolUse` on `Bash` and `Stop`: compare. A changed, added or removed guardrail file exits 2
    with the file names and the fix: restore it (`git checkout -- <file>` or `git restore`) or leave
    the change to a person.
  - The state file is a guardrail path for `protect-paths.sh` (text match) and in the sandbox
    `denyWrite` list. Say in the docs that a determined script can still rewrite it; CI
    `guardrails` stays the binding gate.
- `AGENTS.md.jinja` rule 4 and `CLAUDE.md`: writing a guardrail file by any route (script,
  interpreter, generated file, git command) counts as editing it.
- `sandbox.failIfUnavailable` stays `false`: the sandbox does not exist on native Windows, and
  `true` would stop sessions there. `docs/process/tools.md` (or a new section in the README) says
  where the sandbox runs and that `guardrail-watch.sh` and CI cover the rest.
- Tests: a script that edits `check.config` between two hook calls blocks (exit 2, names the file);
  a person's edit before `UserPromptSubmit` does not; a non-guardrail write does not; a removed and
  an added guardrail file block. All three input parsers where the hook reads JSON.

## 6. #17 — GitHub tools outside the hooks

Claude Code docs (permissions): deny and ask rules accept globs in the tool-name position that match
the full name (`mcp__*__merge_pull_request` covers every server, also `mcp__claude_ai_<server>__…`);
rules with parentheses on `mcp__` tools are skipped in settings files.

- `template/.claude/settings.json` deny: `mcp__*__merge_pull_request`, `mcp__*__push_files`,
  `mcp__*__create_or_update_file`, `mcp__*__delete_file`, `mcp__*__create_branch`,
  `mcp__*__pull_request_review_write`, `mcp__*__enable_pr_auto_merge`, and the release, tag and label
  write tools of the official GitHub MCP server (look up the exact names). Ask:
  `mcp__*__issue_write`, `mcp__*__update_pull_request`. Add the GitLab MCP server's equivalents if
  their names can be verified; otherwise a TODO row.
- `gh api` writes (same class): `git-policy.sh` blocks `gh api` with a write method (`-X`/`--method`
  PUT, POST, PATCH, DELETE, or `-f`/`-F`/`--field`/`--raw-field`/`--input` without `-X GET`, which
  `gh` sends as POST) on these endpoints: `pulls/<n>/merge`, `merges`, `issues/<n>/labels`, `labels`,
  `releases`, `git/refs`, `git/tags`, `contents/`, `pulls/<n>/reviews`, `rulesets`,
  `branches/<b>/protection`, `actions/secrets`, `environments`, `collaborators`, `hooks`. Reads and
  other writes (creating issues and PRs, comments) pass.
- No CI check of who set a label: an agent with the owner's token and the owner look the same.
  `AGENTS.md.jinja` and the README say: the label check needs a separate agent identity (GitHub App
  or bot account); connectors and MCP servers fall under the same rules as Bash.
- Cases: each `gh api` write endpoint blocked; `gh api repos/o/r/issues -f title=x` and GET calls
  allowed. A test that `settings.json` holds the deny and ask rules.

## Finish

- `scripts/lint`, `scripts/check docs`, `tests/template-tests.sh`, `tests/update-tests.sh` with
  `CI=true GITHUB_HEAD_REF=ccr-x GITHUB_BASE_REF=main` exported; zizmor and actionlint on the
  workflows. Expected failures: only the "repo: … equals the rendered template hook" and the root
  `settings.json` comparison, until a person syncs the root copies.
- A patch file for the person with the root copies of every changed hook and `settings.json` (and
  any other root guardrail change), checked with `git apply --check` in a scratch clone.
- `CHANGELOG.md`: `## v0.4.1 (unreleased)` (or the version `scripts/next-version` gives) with Fixed,
  Added and Upgrade notes (the #29 copy step, the new hook, the deny rules).
- Branch `ccr-44b516ef-bl8xmk` restarted from `origin/main`; push once; PR to `main` with the verdict
  per issue and `closes #4, closes #5, closes #15, closes #16, closes #17, closes #29`.

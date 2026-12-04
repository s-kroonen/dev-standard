# Changelog

All releases of dev-standard. A project that updates reads the **Upgrade notes** of every version
between its own and the new one; `scripts/update-standard` prints them. Versioning rules are in
[docs/releasing.md](docs/releasing.md): a renamed or removed standard file or variable, a new
required check or a new manual step is a breaking change (minor while the major version is 0), and
each breaking change ships a Copier migration or an upgrade note.

## v0.4.1 (unreleased)

### Fixed

- `scripts/update-standard` survives its own replacement. `copier update` writes the new script
  while the old one runs, and bash read on at the old byte offset of the new file (a syntax error
  at the first update after v0.3.0, issue 29). The whole body sits in `main()` and the last line
  calls it, so bash parses all of it before the first command.

- `.claude/hooks/git-policy.sh` blocks the environment variables that switch the git hooks off or
  replace them: `LEFTHOOK=`, `LEFTHOOK_EXCLUDE=`, `LEFTHOOK_CONFIG=`, `LEFTHOOK_BIN=`,
  `LEFTHOOK_SKIP=` and `HUSKY=`, as a prefix, after `env`, and after `export`, `declare -x` or
  `set -a`. `LEFTHOOK_QUIET`, `LEFTHOOK_VERBOSE` and `LEFTHOOK_OUTPUT` pass. `git -c "core.hookspath=..."`
  (quoted or in another case) is blocked like `-c core.hooksPath` (issue 16).

- `.claude/hooks/protect-paths.sh` reads a shell command as the shell does, so a read does not
  count as a write: `sed -n 1,60p scripts/repo-settings` (the old pattern took `-settings` for
  `-i`), and a redirect to a scratch file next to a command that names a guardrail path. A redirect,
  `tee`, `cp` (last path or `-t`), `mv`, `rm`, `truncate`, `chmod`, `ln`, `install`, `dd of=`,
  `sed -i` and `git checkout|restore|rm|mv|apply|stash|reset` count when their target is a guardrail
  path, also with `./`, `..` and a variable that the command sets to one. Shells and interpreters
  with `-c`/`-e`, `eval`, `xargs`, `env`, `sudo` and `awk` keep the text rule. `git-policy.sh` lets
  `git config --get`, `--get-all`, `--get-regexp`, `--list`, `--show-origin` and `--show-scope` pass.
  Text inside quotes still counts (issue 4; by design for `bash -c` and `python3 -c`): issue and PR
  text goes through `--body-file`.

- `.claude/hooks/protect-paths.sh` allows Write and Edit of Markdown files in the auto-memory folder
  of this project, `~/.claude/projects/<project>/memory/` (or under `CLAUDE_CONFIG_DIR`), where
  `<project>` is the repository root with every character outside A-Z, a-z and 0-9 replaced by `-`
  (`CLAUDE_CODE_PROJECT_DIR_NAME` beside `CLAUDE_CONFIG_DIR` names it instead; a worktree uses the
  main repository). A path over 200 characters gets a hash from Claude Code that the hook cannot
  derive: then the memory folder of any project is allowed, Markdown only. Settings, hooks,
  `CLAUDE.md`, other files and other projects stay blocked (issue 5).
- `scripts/check hooks` replaces `{HOME}`, `{NAME}` and `{MEMORY}` in the path of an `edit` case, and
  runs every case with a throwaway home folder.

- `.claude/settings.json` denies the GitHub MCP tools that merge, push, branch, approve or label, for
  every server name: `mcp__*__merge_pull_request`, `push_files`, `create_or_update_file`,
  `delete_file`, `create_branch`, `pull_request_review_write`, `enable_pr_auto_merge`, `label_write`,
  `create_repository_ruleset`, `delete_repository` and `actions_run_trigger`; it asks before
  `issue_write` and `update_pull_request`. `git-policy.sh` blocks `gh api` writes (a method of PUT,
  POST, PATCH or DELETE, or a field without `-X GET`) to the endpoints for merges, labels, releases,
  refs, tags, contents, reviews, rulesets, branch protection, secrets, environments, collaborators
  and webhooks, and GraphQL mutations of the same kind. Reads, issues, PRs and comments pass.
  `AGENTS.md` and the README say that connectors and MCP servers follow the shell rules and that a
  check of who set a label needs a separate agent identity (issue 17).

### Added

- `.claude/hooks/guardrail-watch.sh`: records the content hash and executable bit of every file that
  matches `.guardrails` (`SessionStart`, `UserPromptSubmit`; state in `.git/dev-standard/`), and
  compares after each Bash command (`PostToolUse`) and at `Stop`. A changed, added or removed
  guardrail file exits 2 with the file names; `guardrail-watch.sh restore` puts the files back from
  the recorded copies. A script, `make` or a generated file that writes a guardrail file is caught
  (issue 15). `.git/dev-standard` is a guardrail path of `protect-paths.sh` and in the sandbox
  `denyWrite` list. `docs/process/tools.md` says where the sandbox runs and what covers the rest.

### Upgrade notes

- Projects on v0.4.0 or older run the script that the update replaces: start it from a copy for
  the jump to v0.4.1 or later:
  `cp scripts/update-standard "${TMPDIR:-/tmp}/update-standard" && bash "${TMPDIR:-/tmp}/update-standard" <KEY-n> --to vX.Y.Z`.
  An update that stopped with `syntax error near unexpected token` after Copier finished is
  complete up to the post steps: `docs/process/updating.md` ("When an update stops after Copier")
  lists the remaining ones.

## v0.4.0

### Fixed

- `tests/hooks/cases.tsv` renders per AI level (`cases.tsv.jinja`), so `scripts/check hooks` passes
  with every combination of `feature_level`, `bug_level`, `release_level` and `update_level`
  (issue 8).
- The vendored opengrep rule sets (`.opengrep/rules/open/`) are git-ignored: a download that
  `scripts/setup` fetches at the pinned commit; git does not track it. Their documented example
  secrets tripped the push protection on the first push to a public repository. `sast` and
  `canary` fail in CI and skip locally when the folder is missing; the CI jobs fetch the rules
  first (issue 3).
- The Python profile counts tests whatever `-q` level the project's pytest `addopts` adds: the
  list commands (`TEST_LIST_CMD`, `SAFETY_TEST_LIST_CMD`) keep the project's options and read
  both `path::test` lines and `path: N` lines. `test-count` reported 0 tests with `addopts = "-ra -q"`
  (issue 14).
- The format and lint hooks run the stack's tools on the stack's files only: `FORMAT_FILE_GLOB` and
  `LINT_FILE_GLOB` per profile (Python `*.py *.pyi`, Node `*.ts *.tsx *.js *.jsx *.mjs *.cjs`, Rust
  `*.rs`, .NET `*.cs`, Flutter `*.dart`). A `Dockerfile` or a YAML file in a Python project skips
  ruff. A project widens the glob in `project.config`; the writing rule keeps
  running on Markdown and on source comments (issue 25).
- `scripts/setup` exits 0 on a project without its lockfile: it installs the tools, then skips
  `INSTALL_CMD` with a warning that names the lock command and the failing `lockfiles` gate
  (`INSTALL_LOCKFILE` and `INSTALL_LOCK_CMD` per profile). Another `INSTALL_CMD` failure still
  fails setup. `docs/adopting.md` says to commit the lockfile first and to keep the Python tools
  in `[dependency-groups]` (issue 12).
- The SQL sink of `fastapi-input-to-dangerous-sink` matches an `.execute()` call whose query is
  built from parts: an f-string, `+`, `%`, `.format(...)`, or `text(...)` around one of those, also
  when an assignment builds the query before the call. `pipeline.execute(run.id, ...)`,
  parameterised queries and ORM statements stay silent. The canary keeps the planted
  injection and adds a variable form and two silent cases (issue 9).
- The Stop hook runs its stages under `STOP_TIMEOUT` (default 540 s, below the 600 s hook limit).
  A slower suite ends with a message that a person sets `STOP_STAGES=fast` in `project.config`; the
  hook does not report it as a failing check. The default `STOP_STAGES` stay (issue 11).
- `scripts/check` tells a finding from a scanner that could not run. Exit 1 is a finding. Docker
  exit 125 and 126 and any other code read `FAIL <stage>: <tool> could not run (exit <n>), not a
  finding`, with the last output lines and a hint; the stage still fails, and the Stop hook shows
  the same text. The malicious-package gate uses the same wording (issue 28).
- The Docker fallback runs from Git Bash. `docker run` gets `MSYS_NO_PATHCONV=1` and
  `MSYS2_ARG_CONV_EXCL=*` (`-w /scan` stays `-w /scan` instead of `C:/Program Files/Git/scan`), the project
  path in Windows form for `-v`, and `safe.directory` for gitleaks. A git worktree mounts its git
  directory where the `.git` file names it; in Git Bash the stage says that a worktree needs the
  native tool (issue 28).
- `scripts/check` adds `.tools/bin` to `PATH` with the project path in the form `pwd` prints, so a
  `C:/...` path from git does not split `PATH` in Git Bash (issue 28).
- `copier copy` and `copier update` run on Windows. Copier runs task and migration strings through
  `cmd.exe`, which stopped the copy at `scripts/sync-constitution` and wrote `$(date +%F)` for
  `__TODAY__`. Each task and migration calls `bash` with a script and arguments; the shell steps
  live in `migrations/after-copy.sh` and `migrations/after-update.sh`. On Windows, both stop with
  a message when `bash` is not the bash of Git for Windows (WSL), so run Copier from Git Bash
  (issue 28).
- Line endings on Windows. Git for Windows sets `core.autocrlf=true`, so a checkout wrote every
  text file with CRLF, and `read` in the scripts kept the CR. A new `.gitattributes`
  (`* text=auto eol=lf`, CRLF for `*.bat` and `*.cmd`) keeps every checkout LF. The `python` input
  parser of the hooks writes no CR before its newline: on Windows it ended each path in `\r`, and
  an Edit-tool change to a guardrail file whose pattern ends in `$` (`check.config`, `AGENTS.md`)
  passed when `jq` was missing. The `hooks` stage strips a CR from each case of a CRLF case file
  (issue 28).
- `jq.exe` on Windows ends each output line with CRLF. With jq installed, the hooks read a path
  as `check.config\r`, and the same guardrails let an Edit-tool change pass. The jq output of the
  hooks loses the CR; `scripts/check`, `scripts/repo-settings` and `scripts/verify-package` wrap
  jq the same way (STD-98).

### Added

- Native tools on Windows: in Git Bash, `scripts/install-tools` installs the pinned Windows builds
  of gitleaks, trivy, osv-scanner, opengrep, lefthook and vale into `.tools/bin`, checksum-verified
  (`*_SHA256_WINDOWS` in `check.config`). A tool that fails to download or verify is reported and
  skipped. `scripts/setup` installs the git hooks with the Windows lefthook and prints which
  scanners run natively and which through Docker (issue 28).
- `docs/process/tools.md`: which tool runs where, how `scripts/setup` decides, the requirements per
  platform and the meaning of each "could not run" message (issue 28).
- Signed commits on `main` and `dev`: `scripts/repo-settings` adds the ruleset rule
  `required_signatures` (`REQUIRE_SIGNED_COMMITS=true` by default, `false` leaves it out), and
  `verify` reports it when it is missing. GitHub signs the squash and merge commits it creates. The
  generated `docs/process/workflow.md` explains the SSH signing set-up in a new section, "Signed
  commits and tags", and the release step tags with `git tag -s` (STD-98).

### Documentation

- README, "After creating": a person pushes `dev` and `dev:main` first and runs
  `scripts/repo-settings apply` second (issue 7). The first commit of a new repository passes the
  branch check; a repository that already has a commit makes it once with `ALLOW_BRANCH=1`. This
  works as designed (issue 6). The generated `docs/process/workflow.md` repeats both steps.

### Upgrade notes

- `tests/hooks/cases.tsv` is a rendered template file (`cases.tsv.jinja` in the standard): the rows of
  the work-type branches follow the project's AI levels. The file keeps its path in the project and
  stays a standard file that every update replaces. Own cases go into `tests/hooks/project-cases.tsv`.
- A project that committed `.opengrep/rules/open/` removes it from git once:
  `git rm -r --cached .opengrep/rules/open`, then commit. The update adds the folder to
  `.gitignore`; `scripts/post-update` reports a tracked folder.
- `check.config` gains `*_SHA256_WINDOWS` pins and the project gains `docs/process/tools.md`; both
  are standard files, so an update needs no edit. On Windows, run `bash scripts/setup` in Git Bash
  once to install the Windows builds. A scanner that exits with a code other than 0 and 1
  reads "could not run, not a finding"; the stage fails as before.
- The project gains `.gitattributes` (LF line endings). A project with its own `.gitattributes`
  resolves one conflict and keeps the `eol=lf` line. A Windows checkout keeps its CRLF files until
  git writes them again: on a clean tree, `git rm -rq --cached . && git reset -q --hard` once.
  `git add --renormalize .` then shows any file that was committed with CRLF.
- `scripts/repo-settings apply` requires signed commits on `main` and `dev`. Before running it,
  each person who pushes or merges sets up commit signing. The key goes on GitHub as a signing key
  (`docs/process/workflow.md`, "Signed commits and tags"). GitHub then refuses a merge commit of a
  PR with an unsigned commit; a squash merge passes. A project that does not want the rule
  runs `REQUIRE_SIGNED_COMMITS=false scripts/repo-settings apply`.

## v0.3.0

### Added

- File ownership for clean updates: standard files, project files (`_skip_if_exists` in
  `copier.yml`) and shared files with a marked project section
  (`docs/process/updating.md` in every project).
- `project.config`: the project's own settings, sourced after `check.config` by `scripts/check`,
  `scripts/setup`, `scripts/update-rules` and the hooks.
- Extension points that updates never touch: `.opengrep/rules/project/`, `.vale/styles/Project/`,
  `tests/hooks/project-cases.tsv`.
- `scripts/update-standard <KEY-n> [--to vX.Y.Z]`, the skill `/update-standard` and the Copier
  question `update_level` (work type "Standard update").
- `scripts/post-update`: constitution copy and vendored rule sets after a merge.
- `scripts/check standard-version` and a weekly CI job: a newer version prints its upgrade notes.
- `tests/update-tests.sh` and the CI job `update-test`: every release is proven to update projects
  of the previous release and of v0.1.0 without conflicts.
- `docs/adopting.md`: adopt a repository that did not start from the standard.
- This changelog, `docs/releasing.md` and a release workflow for this repository.

### Changed

- `check.config` is a standard file that every update replaces. Coverage thresholds, `VALE_EXCLUDE`
  and the stack-layer variables move to `project.config`.
- `AGENTS.md`, `CLAUDE.md`, `CONSTITUTION.md`, `.guardrails`, `lefthook.yml`, `.gitignore` and
  `CODEOWNERS` end with a marker line; the standard never edits below it.
- `CODEOWNERS`, `.trivyignore.yaml`, `osv-scanner.toml` and `docs/security-exceptions.md` are
  project files.
- Copier tasks that read shared files (constitution sync, rule vendoring) run as a migration after
  the merge instead of a task before it.
- The README of generated projects documents updates; generation examples use `gh:<owner>/dev-standard`.

### Fixed

- `scripts/update-rules`, `scripts/setup`, `scripts/install-tools`, `scripts/repo-settings` and
  `scripts/next-version` work outside a git repository, so a task never aborts an update that
  runs in a temporary copy.
- The synced constitution copy is current after `copier update`.
- A relative `_src_path` stops `scripts/update-standard` with the fix; the README examples use
  `gh:<owner>/dev-standard`.

### Upgrade notes

- A Copier migration moves the project's values from `check.config` into `project.config` and
  restores `check.config`. Review `project.config` and the diff of `check.config` in the PR.
  Edited pinned-tool versions in `check.config` are dropped.
- The first update from v0.1.0 or v0.2.0 runs with `copier update --trust --defaults --skip-tasks
  --conflict inline --vcs-ref v0.3.0`, then `scripts/post-update`; `scripts/update-standard`
  exists from v0.3.0 on. A plain update without `--skip-tasks` runs the `scripts/update-rules` of
  the old release in a temporary copy that is not a git repository, and on bash 5.3 (Ubuntu 26.04)
  it stops with "cd: null directory". The migration still runs with `--skip-tasks`.
- Shared files gain a marker line. A project that appended its own text at the end of `CLAUDE.md`,
  `lefthook.yml`, `.gitignore` or `CODEOWNERS` resolves one conflict there: its text goes below the
  marker.
- New guardrail files: `project.config` (also in `CODEOWNERS` and the sandbox `denyWrite` list of
  `.claude/settings.json`). Run `scripts/check hooks` after the update.
- New Copier question `update_level` (default `ai-assist`: an update rewrites guardrail files, so a person runs `scripts/update-standard`) and the branch pattern
  `chore/<KEY>-<n>-update-dev-standard` for agents.
- If `_src_path` in `.copier-answers.yml` is a relative path, set it to `gh:<owner>/dev-standard`
  before updating.

## v0.2.0

### Added

- The writing rule (`docs/process/writing.md`), enforced by Vale (pinned, offline `DevStandard`
  style) on Markdown, source comments and PR text; the PostToolUse hook `lint-file.sh`.
- AI attribution in `AGENTS.md` and the README only; commit, PR title and PR body checks reject
  watermarks.
- dev-standard runs its own CI, hooks and guardrails with the issue key `STD`.

### Changed

- The merge request template and the Node profile gain the writing-rule entries.

### Upgrade notes

- Run `scripts/setup` to install Vale; `scripts/check docs` fails in CI without it.

## v0.1.0

### Added

- The Copier template and the Spec Kit preset for day 0 of a project: constitution, agent rules and
  work types with AI levels, Claude Code hooks and sandbox, `scripts/check` as the one entry point
  (quality, security, test integrity, canaries), GitHub and GitLab CI, release and repo-settings
  scripts, and the stack-layer playbook.

### Upgrade notes

- None: the first release.

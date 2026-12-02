# PLAN — #28: tools on Windows (Git Bash), and "could not run" is not a finding

Built on the branch of PR #27 (`ccr-44b516ef-bl8xmk`), which changes the same scripts. Evidence and
spec: issue #28. Confirmed cause: from Git Bash, `-w /scan` reaches Docker as
`C:/Program Files/Git/scan` (MSYS path conversion); the same `docker run` works from PowerShell.
Second gap: `scripts/install-tools` has no Windows builds, so lefthook and every scanner are
missing on Windows.

The rule stays: every scanner runs on every platform. Skipping a stage on Windows is not a fix.

## Rules for the build

The rules of `AGENTS.md` hold: versions and checksums from the release pages (at least 14 days old,
the same versions as the Linux pins), a failing and a passing case per change, the writing rule,
no AI watermark. One commit per part, scope `fix(STD-97)`; new `TODO.md` rows use `STD-?`.
Guardrail files of this repository's root (`.guardrails`) are not edited by the agent: a needed
root change goes into the PR body under "Needs a person".

## A. "Could not run" is not a finding (all platforms, first)

`run_tool` in `template/scripts/check` marks every exit other than 0 and 127 as a failed stage.

1. Per tool, the exit codes that mean findings: gitleaks 1 (`--exit-code 1`), trivy 1
   (`--exit-code 1`), osv-scanner 1, opengrep 1 (`--error`). Docker 125, 126, 127: the container or
   command did not start. Any other code: tool error. Check each tool's documented codes by running
   it (a finding, a bad flag, a missing path).
2. Output for an error: `FAIL <stage>: <tool> could not run (exit <n>), not a finding`, the last
   lines of the tool's output, and a hint (install the tool with `scripts/setup`, start Docker, see
   `docs/process/tools.md`). It stays a failed stage; only the message differs. Locally, 127 for a
   missing tool keeps today's behaviour (skip locally, fail in CI).
3. The Stop hook (`run-checks.sh`) passes the message through unchanged.
4. Tests: stub tools and a stub `docker` on `PATH` that exit 1, 2 and 125, for every stage that
   uses `run_tool` (`secrets`, staged secrets, `deps`, `sast`, `config`, `licenses`, the
   malicious-package gate); a finding reads as a finding, the others as "could not run".

## B. Native tools on Windows (Git Bash)

1. `scripts/install-tools` (template, and the root wrapper keeps delegating) detects Git Bash on
   Windows (`uname -s` = `MINGW64_NT-*` or `MSYS_NT-*`, x86_64) and installs the pinned Windows
   builds into `.tools/bin`: gitleaks, trivy, osv-scanner, opengrep (if a Windows build exists;
   otherwise Docker), vale, lefthook, actionlint, shellcheck (root only). Checksums in
   `check.config` next to the Linux ones (`*_SHA256_WINDOWS`), taken from each release's checksums
   file. Archives: use what Git for Windows ships (`unzip` or `tar`); verify on the Windows runner.
2. macOS: keep the Homebrew/Docker message (out of scope).
3. A tool without a Windows build, or a failed download, is not fatal: `scripts/setup` prints which
   tools run natively and which through Docker, and continues.
4. `scripts/setup`: lefthook from `.tools/bin` installs the git hooks on Windows too.
5. Windows entry point: Git Bash (Claude Code runs the scripts there; a person runs
   `bash scripts/setup`). No PowerShell versions.

## C. Docker fallback from Git Bash

In `tool_in` (and `image` and any other `docker run` in `scripts/check`):

1. `MSYS_NO_PATHCONV=1` and `MSYS2_ARG_CONV_EXCL='*'` for the Docker call only.
2. The host path in Windows form for `-v` (`cygpath -w`, or `pwd -W`) when running under Git Bash.
3. Tools that read git get `safe.directory` through `-e GIT_CONFIG_COUNT=1 -e
   GIT_CONFIG_KEY_0=safe.directory -e GIT_CONFIG_VALUE_0=/scan`.
4. A worktree (`.git` is a file): mount the git common directory at the path the file names, or fail
   with a message that worktrees need the native tool. Test the Linux side with a real worktree.
5. Tests: a stub `uname` (`MINGW64_NT-10.0`), stub `cygpath` and a stub `docker` that writes its
   arguments and environment to a file: `-w /scan` arrives unchanged, `MSYS_NO_PATHCONV=1` is set,
   the volume uses the Windows path, `safe.directory` is set. On Linux, the call stays as today.

## D. CI and docs

1. CI job on `windows-latest` with `shell: bash` in this repository's `.github/workflows/ci.yml`:
   generate a project, `scripts/setup` installs the Windows builds with checksums and the git
   hooks, `scripts/check secrets` and `scripts/check fast` run natively. `ci.yml` is a guardrail of
   this repository: if the edit is refused, write the job into the PR body under "Needs a person".
   GitHub's Windows runners have no Linux containers: the Docker fallback on Windows stays a manual
   check, listed in the PR.
2. `template/docs/process/tools.md`: which tools run where (native, Docker), how `scripts/setup`
   decides, requirements per platform (Linux; Windows with Git for Windows and optionally Docker
   Desktop; macOS with Homebrew or Docker), and what each "could not run" message means. Linked from
   the README "Requirements" and from `docs/adopting.md`.
3. `CHANGELOG.md` v0.3.1 (unreleased): Fixed and Added entries; Upgrade notes if a pin or a file
   appears.

## E. Finish

- `scripts/lint`, `scripts/check docs`, `tests/template-tests.sh`, `tests/update-tests.sh` with
  `CI=true GITHUB_HEAD_REF=ccr-x GITHUB_BASE_REF=main` exported; zizmor and actionlint on the
  workflows. The three root hook copies from PR #27 still fail (a person syncs them); nothing else.
- Push to `ccr-44b516ef-bl8xmk` once. Add `closes #28` and the #28 summary to the body of PR #27.

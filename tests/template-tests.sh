#!/usr/bin/env bash
#
# Tests of the template itself: generates throwaway projects and checks that the stages of
# scripts/check pass and fail where they should. Needs uv, git, jq, node/npm (docs lint), network
# (PyPI, npm, Copier, Spec Kit) and the pinned scanners on PATH (gitleaks, trivy, opengrep, vale); the checks of this
# repository itself run at the end (shellcheck, zizmor via uvx).
#
#   tests/template-tests.sh [workdir]        (default: a new temp dir; kept, its path is printed)
#
# osv.dev is not needed: the malicious-package gate is tested with a stub osv-scanner.
set -uo pipefail
# The suite is independent of the CI it runs in: scripts/check reads these variables, and the cases
# that test CI mode set CI=1 themselves.
unset CI GITHUB_ACTIONS GITHUB_HEAD_REF GITHUB_BASE_REF GITLAB_CI CI_COMMIT_REF_NAME
for v in $(compgen -v | grep '^CI_MERGE_REQUEST_'); do unset "$v"; done
here="$(cd "$(dirname "$0")/.." && pwd)"
export PATH="$here/.tools/bin:$PATH"   # pinned tools from scripts/setup (same as CI)
work="${1:-$(mktemp -d)}"; mkdir -p "$work"; cd "$work" || exit 1
work="$PWD"
res="$work/results.txt"; : > "$res"
# A docker that is not running: with it first on PATH, a missing scanner has no container fallback.
nodocker="$work/nodocker"; mkdir -p "$nodocker"; printf '#!/usr/bin/env bash\nexit 1\n' > "$nodocker/docker"; chmod +x "$nodocker/docker"
strip() { sed 's/\x1b\[[0-9;]*m//g'; }
G() { git -c user.name=t -c user.email=t@t "$@"; }
# expect <name> <want exit> <command...>  (output of the command is shown only on a mismatch)
expect() {
    local name="$1" want="$2"; shift 2
    local out rc; out="$("$@" 2>&1)"; rc=$?; out="$(strip <<<"$out")"
    if [[ "$rc" == "$want" ]]; then echo "ok   $name" | tee -a "$res"
    else echo "FAIL $name (exit $rc, want $want)" | tee -a "$res"; sed 's/^/       /' <<<"$out" | tail -n 12; fi
}
# expect_out <name> <regex that must appear> <command...>
expect_out() {
    local name="$1" re="$2"; shift 2
    local out; out="$("$@" 2>&1 | strip)"
    if grep -qE -- "$re" <<<"$out"; then echo "ok   $name" | tee -a "$res"
    else echo "FAIL $name (no match for: $re)" | tee -a "$res"; sed 's/^/       /' <<<"$out" | tail -n 12; fi
}
gen() { # dir stack [extra --data ...]
    local d="$1" st="$2"; shift 2
    uvx --from copier==9.7.1 copier copy --trust --defaults --vcs-ref HEAD "$here" "$d" \
        --data project_name=T --data issue_key=TST --data stack="$st" --data platform=github "$@" >/dev/null 2>&1
}
commit_all() { (cd "$1" && git add -A && G commit -q --no-verify -m init && git update-ref refs/remotes/origin/dev HEAD); }

echo "== day 0 (stack none): everything green, also in CI mode"
gen none none; commit_all none
(
cd none || exit 1
expect "none: scripts/check all" 0 scripts/check all
expect "none: scripts/check all with CI=1" 0 env CI=1 scripts/check all
expect_out "none: stack-layer skips without code" "SKIP stack-layer" scripts/check stack-layer
)

echo "== vendored opengrep rules: a download, not committed (a fresh clone vendors them)"
(
cd none || exit 1
expect "rules: the project has the vendored rule sets" 0 test -f .opengrep/rules/open/SOURCE
expect "rules: .gitignore ignores .opengrep/rules/open/" 0 git check-ignore -q .opengrep/rules/open/SOURCE
expect "rules: no file of the folder is tracked" 1 bash -c 'git ls-files .opengrep/rules/open | grep -q .'
expect "rules: scripts/post-update is quiet while nothing is tracked" 0 bash -c '! scripts/post-update 2>&1 | grep -q "is tracked by git"'
git add -f .opengrep/rules/open/SOURCE
expect_out "rules: post-update names the removal of a tracked folder" "git rm -r --cached .opengrep/rules/open" scripts/post-update
git rm -q --cached .opengrep/rules/open/SOURCE
)
rm -rf clone; git clone -q none clone
(
cd clone || exit 1
# The tools come from PATH (the pinned ones of this repository): no download of the binaries here.
printf '#!/usr/bin/env bash\nexit 0\n' > scripts/install-tools
expect "clone: the rule sets are missing before setup" 1 test -e .opengrep/rules/open
expect "clone: sast fails in CI without the rule sets" 1 env CI=1 scripts/check sast
expect "clone: canary fails in CI without the rule sets" 1 env CI=1 scripts/check canary
expect_out "clone: sast skips locally and says to run scripts/setup" "run scripts/setup" scripts/check sast
expect "clone: scripts/setup vendors the rule sets and exits 0" 0 scripts/setup
expect "clone: the rule sets exist after setup" 0 test -f .opengrep/rules/open/SOURCE
expect_out "clone: setup reports the scanners that run natively" "gitleaks +runs natively" scripts/setup
expect_out "clone: setup reports a scanner with neither binary nor Docker" "gitleaks +NOT available: no binary and no running Docker" env PATH="$work/nodocker:/usr/bin:/bin" scripts/setup
expect "clone: sast passes after setup (CI mode)" 0 env CI=1 scripts/check sast
expect "clone: canary passes after setup (CI mode)" 0 env CI=1 scripts/check canary
expect "clone: post-update does not vendor the rule sets again" 0 bash -c '! scripts/post-update 2>&1 | grep -q "vendoring them"'
)
expect "rules: checks.yml vendors the rules before sast and canary" 0 grep -q "if: matrix.stage == 'sast' || matrix.stage == 'canary'" none/.github/workflows/checks.yml

echo "== a scanner that could not run is not a finding (issue 28)"
rcstub="$work/rcstub"; mkdir -p "$rcstub"
for t in gitleaks trivy osv-scanner opengrep; do printf '#!/usr/bin/env bash\necho "stub %s output"\nexit "${STUB_RC:-0}"\n' "$t" > "$rcstub/$t"; done
# A stub docker: `docker info` works, `docker run` exits with STUB_RC.
printf '#!/usr/bin/env bash\n[[ "$1" == info ]] && exit 0\necho "stub docker: the container did not start" >&2\nexit "${STUB_RC:-0}"\n' > "$rcstub/docker"
chmod +x "$rcstub"/*
# The scanners are not on this PATH, so every tool call goes through the stub docker.
dockerpath="$work/dockeronly"; mkdir -p "$dockerpath"; cp "$rcstub/docker" "$dockerpath/docker"
(
cd none || exit 1
for stage in secrets fast deps licenses sast config; do
    expect "tools: $stage: exit 1 is a finding (fails)" 1 env STUB_RC=1 PATH="$rcstub:$PATH" scripts/check "$stage"
    expect "tools: $stage: exit 1 is not reported as could not run" 0 bash -c '! env STUB_RC=1 PATH="$0:$PATH" scripts/check "$1" 2>&1 | grep -q "could not run"' "$rcstub" "$stage"
    expect_out "tools: $stage: exit 2 reads as could not run" "could not run \(exit 2\), not a finding" env STUB_RC=2 PATH="$rcstub:$PATH" scripts/check "$stage"
    expect "tools: $stage: exit 2 still fails the stage" 1 env STUB_RC=2 PATH="$rcstub:$PATH" scripts/check "$stage"
    # opengrep has no container image: its only path is the binary.
    [[ "$stage" == sast ]] || expect_out "tools: $stage: Docker exit 125 reads as could not run" "could not run \(exit 125\), not a finding" env STUB_RC=125 PATH="$dockerpath:/usr/bin:/bin" scripts/check "$stage"
    expect "tools: $stage: the stub tools at exit 0 pass" 0 env STUB_RC=0 PATH="$rcstub:$PATH" scripts/check "$stage"
done
expect_out "tools: the message names the tool and points to tools.md" "gitleaks could not run \(exit 2\)" env STUB_RC=2 PATH="$rcstub:$PATH" scripts/check secrets
expect_out "tools: the message carries the last output lines" "stub gitleaks output" env STUB_RC=2 PATH="$rcstub:$PATH" scripts/check secrets
# The Stop hook hands the message to the agent unchanged.
rm -rf "$work/stophook"; git clone -q "$work/none" "$work/stophook"
(
cd "$work/stophook" || exit 1
echo 'STOP_STAGES="secrets"' > project.config; echo change > changed.txt
expect_out "tools: the Stop hook passes the could-not-run message through" "gitleaks could not run \(exit 2\), not a finding" env STUB_RC=2 PATH="$rcstub:$PATH" CLAUDE_PROJECT_DIR="$PWD" .claude/hooks/run-checks.sh
)
expect_out "tools: malicious-package gate: exit 2 in CI reads as could not run" "osv-scanner could not run \(exit 2\), not a finding" env CI=1 STUB_RC=2 PATH="$rcstub:$PATH" scripts/check deps
expect_out "tools: a missing tool without Docker still skips locally" "SKIP secrets \(full history\) \(tool not installed\)" env PATH="$nodocker:/usr/bin:/bin" scripts/check secrets
expect "tools: a missing tool without Docker fails in CI" 1 env CI=1 PATH="$nodocker:/usr/bin:/bin" scripts/check secrets
)

echo "== native tools on Windows (Git Bash): stub uname and curl, fake release files (issue 28)"
winfix="$work/winfix"; winbin="$work/winstub"; rm -rf "$winfix" "$winbin"; mkdir -p "$winfix" "$winbin"
(
cd none || exit 1
# shellcheck source=/dev/null
source ./check.config
python3 - "$winfix" "$GITLEAKS_VERSION" "$TRIVY_VERSION" "$VALE_VERSION" <<'PY'
import sys, zipfile, os
d, gl, tr, va = sys.argv[1:]
def z(name, members):
    with zipfile.ZipFile(os.path.join(d, name), "w") as f:
        for m in members: f.writestr(m, "#!/usr/bin/env bash\necho fake " + m + "\n")
z(f"gitleaks_{gl}_windows_x64.zip", ["gitleaks.exe", "README.md"])
z(f"trivy_{tr}_windows-64bit.zip", ["trivy.exe", "contrib/html.tpl"])
z(f"vale_{va}_Windows_64-bit.zip", ["vale.exe"])
z("opengrep_windows_x86.zip", ["opengrep.exe", "libgmp-10.dll"])
PY
printf '#!/usr/bin/env bash\necho fake osv\n' > "$winfix/osv-scanner_windows_amd64.exe"
printf '#!/usr/bin/env bash\necho fake lefthook\n' | gzip -c > "$winfix/lefthook_${LEFTHOOK_VERSION}_Windows_x86_64.gz"
)
# A stub uname (Git Bash on Windows) and a stub curl that serves the fake files; STUB_BAD names one file that fails.
cat > "$winbin/uname" <<'STUB'
#!/usr/bin/env bash
case "$1" in -s) echo "${STUB_UNAME:-MINGW64_NT-10.0-26100}" ;; -m) echo x86_64 ;; *) echo "${STUB_UNAME:-MINGW64_NT-10.0-26100}" ;; esac
STUB
cat > "$winbin/curl" <<'STUB'
#!/usr/bin/env bash
out=""; url=""
while [[ $# -gt 0 ]]; do case "$1" in -o) out="$2"; shift 2 ;; -*) shift ;; *) url="$1"; shift ;; esac; done
f="${url##*/}"
[[ -n "${STUB_BAD:-}" && "$f" == *"$STUB_BAD"* ]] && { echo "curl: (22) 404" >&2; exit 22; }
cp "$STUB_FIXTURES/$f" "$out"
STUB
chmod +x "$winbin"/*
rm -rf winproj; cp -r none winproj
(
cd winproj || exit 1
# The checksums of the fake files replace the real ones (a later assignment wins).
{ for pair in GITLEAKS:gitleaks_*_windows_x64.zip TRIVY:trivy_*_windows-64bit.zip VALE:vale_*_Windows_64-bit.zip OPENGREP:opengrep_windows_x86.zip OSV:osv-scanner_windows_amd64.exe LEFTHOOK:lefthook_*_Windows_x86_64.gz; do
      printf '%s_SHA256_WINDOWS="%s"\n' "${pair%%:*}" "$(sha256sum "$winfix"/${pair#*:} | cut -d' ' -f1)"; done; } >> check.config
export STUB_FIXTURES="$winfix"
expect "windows: scripts/install-tools succeeds under Git Bash" 0 env PATH="$winbin:$PATH" scripts/install-tools
for f in gitleaks.exe trivy.exe osv-scanner.exe opengrep.exe libgmp-10.dll lefthook.exe vale.exe; do
    expect "windows: .tools/bin/$f is installed" 0 test -f ".tools/bin/$f"
done
expect "windows: the archive's extra files are not installed" 1 test -e .tools/bin/README.md
rm -rf .tools
expect "macOS: scripts/install-tools is rejected with a pointer to Homebrew and Docker" 1 env STUB_UNAME=Darwin PATH="$winbin:$PATH" scripts/install-tools
expect_out "windows: a failed download is not fatal and is reported" "Not installed natively: vale" env STUB_BAD=vale PATH="$winbin:$PATH" scripts/install-tools
expect "windows: a failed download leaves the other tools installed" 0 test -f .tools/bin/gitleaks.exe
expect "windows: the failed tool is absent" 1 test -e .tools/bin/vale.exe
rm -rf .tools
# A checksum mismatch is a failed download: nothing unverified is installed.
sed -i 's/^GITLEAKS_SHA256_WINDOWS=.*/GITLEAKS_SHA256_WINDOWS="0000000000000000000000000000000000000000000000000000000000000000"/' check.config
expect_out "windows: a checksum mismatch is reported" "Checksum mismatch for .*gitleaks" env PATH="$winbin:$PATH" scripts/install-tools
expect "windows: a checksum mismatch installs nothing unverified" 1 test -e .tools/bin/gitleaks.exe
expect "windows: a failed install does not fail scripts/install-tools" 0 env PATH="$winbin:$PATH" scripts/install-tools gitleaks
rm -rf .tools
# On Linux the same failure stays fatal.
expect "linux: a failed download stays fatal" 1 env PATH="$winbin:$PATH" STUB_UNAME=Linux scripts/install-tools gitleaks
)

echo "== Docker fallback from Git Bash: stub uname, cygpath and docker (issue 28)"
dockrec="$work/dockrec"; rm -rf "$dockrec"; mkdir -p "$dockrec"
# A docker that records its arguments and the MSYS variables of its environment in $STUB_LOG.
cat > "$dockrec/docker" <<'STUB'
#!/usr/bin/env bash
[[ "$1" == info ]] && exit 0
{ printf 'ARG %s\n' "$@"; env | grep -E '^(MSYS_NO_PATHCONV|MSYS2_ARG_CONV_EXCL)=' | sed 's/^/ENV /'; } > "$STUB_LOG"
exit 0
STUB
printf '#!/usr/bin/env bash\n[[ "$1" == -w ]] || exit 1\nprintf "C:\\\\win%%s\\n" "${2//\\//\\\\}"\n' > "$dockrec/cygpath"
chmod +x "$dockrec"/*
(
cd none || exit 1
bash_path="$dockrec:/usr/bin:/bin"
log="$work/docker.log"
# Git Bash: the path conversion is off, the host path is in Windows form, git trusts the mount.
rm -f "$log"; env STUB_LOG="$log" STUB_UNAME=MINGW64_NT-10.0-26100 PATH="$work/winstub:$bash_path" scripts/check secrets >/dev/null 2>&1
expect "docker: Git Bash: the secrets stage calls docker run" 0 test -s "$log"
expect "docker: Git Bash: -w /scan reaches Docker unchanged" 0 bash -c 'grep -A1 -x -- "ARG -w" "$0" | grep -qx "ARG /scan"' "$log"
expect "docker: Git Bash: MSYS_NO_PATHCONV=1 is set for the call" 0 grep -qx "ENV MSYS_NO_PATHCONV=1" "$log"
expect "docker: Git Bash: MSYS2_ARG_CONV_EXCL=* is set for the call" 0 grep -qxF "ENV MSYS2_ARG_CONV_EXCL=*" "$log"
expect "docker: Git Bash: the volume uses the Windows path" 0 grep -qE '^ARG C:\\win\\.*:/scan:ro$' "$log"
expect "docker: Git Bash: safe.directory is set through the environment" 0 bash -c 'grep -qx "ARG GIT_CONFIG_VALUE_0=/scan" "$0" && grep -qx "ARG GIT_CONFIG_KEY_0=safe.directory" "$0" && grep -qx "ARG GIT_CONFIG_COUNT=1" "$0"' "$log"
# Linux: the call stays as before (no conversion variables, the host path as it is).
rm -f "$log"; env STUB_LOG="$log" PATH="$bash_path" scripts/check secrets >/dev/null 2>&1
expect "docker: Linux: no MSYS variables" 1 grep -q "ENV MSYS" "$log"
expect "docker: Linux: the volume is the plain host path" 0 grep -qxF "ARG $PWD:/scan:ro" "$log"
expect "docker: Linux: -w /scan" 0 bash -c 'grep -A1 -x -- "ARG -w" "$0" | grep -qx "ARG /scan"' "$log"
expect "docker: Linux: gitleaks gets safe.directory" 0 grep -qx "ARG GIT_CONFIG_VALUE_0=/scan" "$log"
# A tool that does not read git gets no git configuration.
rm -f "$log"; env STUB_LOG="$log" PATH="$bash_path" scripts/check config >/dev/null 2>&1
expect "docker: trivy gets no git configuration" 1 grep -q "ARG GIT_CONFIG" "$log"
)
# A worktree: its .git file names a directory outside the mount.
rm -rf "$work/wtmain" "$work/wt"; git clone -q "$work/none" "$work/wtmain"; G -C "$work/wtmain" worktree add -q "$work/wt" -b wtbranch
(
cd "$work/wt" || exit 1
log="$work/docker-wt.log"; common="$(cd "$work/wtmain" && cd "$(git rev-parse --git-common-dir)" && pwd)"
expect "docker: the worktree has a .git file" 0 test -f .git
rm -f "$log"; env STUB_LOG="$log" PATH="$dockrec:/usr/bin:/bin" scripts/check secrets >/dev/null 2>&1
expect "docker: Linux worktree: the git directory is mounted where the .git file names it" 0 grep -qxF "ARG $common:$common:ro" "$log"
expect_out "docker: Git Bash worktree: the stage says the worktree needs the native tool" "git worktree.*Install gitleaks natively" env STUB_LOG="$log" STUB_UNAME=MINGW64_NT-10.0-26100 PATH="$work/winstub:$dockrec:/usr/bin:/bin" scripts/check secrets
expect "docker: Git Bash worktree: the stage fails" 1 env STUB_LOG="$log" STUB_UNAME=MINGW64_NT-10.0-26100 PATH="$work/winstub:$dockrec:/usr/bin:/bin" scripts/check secrets
)
rm -rf "$work/wt" "$work/wtmain"

echo "== Copier tasks and migrations on Windows: no cmd.exe syntax, the OS check of the scripts (issue 28)"
# On Windows, Copier runs a task string through cmd.exe: shell syntax and a bare script path fail.
taskcheck="$work/taskcheck.py"
cat > "$taskcheck" <<'PY'
import re, sys, yaml
conf = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
bad = []
for kind in ("_tasks", "_migrations"):
    for t in conf.get(kind, []):
        cmd = t["command"] if isinstance(t, dict) else t
        if isinstance(cmd, list):
            continue
        text = re.sub(r"\{\{.*?\}\}", "", cmd)
        if re.search(r"[|&;<>`]|\$\(", text) or "/" in cmd.split()[0]:
            bad.append(kind + ": " + cmd)
for b in bad:
    print("cmd.exe cannot run " + b)
sys.exit(1 if bad else 0)
PY
pyy() { uvx --from pyyaml==6.0.4 python -I "$@"; }
expect "copier: tasks and migrations hold no cmd.exe syntax" 0 pyy "$taskcheck" "$here/copier.yml"
sed 's|^  - command: bash scripts/update-rules$|  - command: scripts/update-rules|' "$here/copier.yml" > "$work/copier-path.yml"
expect "copier: a task that is a bare script path fails the check" 1 pyy "$taskcheck" "$work/copier-path.yml"
sed 's|^_tasks:$|&\n  - command: grep -rl x . \| xargs -r true|' "$here/copier.yml" > "$work/copier-pipe.yml"
expect "copier: a task with a pipe fails the check" 1 pyy "$taskcheck" "$work/copier-pipe.yml"
expect "copier: a new project has no __TODAY__ left" 1 grep -rq --exclude-dir=.git __TODAY__ none
tc="$work/taskcopy"; rm -rf "$tc"; mkdir -p "$tc/scripts"
printf 'date: __TODAY__\n' > "$tc/a.md"
printf '#!/usr/bin/env bash\ntouch post-update.ran\n' > "$tc/scripts/post-update"
(
cd "$tc" || exit 1
expect "after-copy: Windows with a bash that is not Git Bash (WSL) stops" 1 env STUB_UNAME=Linux PATH="$work/winstub:$PATH" bash "$here/migrations/after-copy.sh" windows
expect_out "after-copy: the stop names Git Bash" "Run Copier from Git Bash" env STUB_UNAME=Linux PATH="$work/winstub:$PATH" bash "$here/migrations/after-copy.sh" windows
expect "after-copy: the stop leaves the directory without a repository" 1 test -d .git
expect "after-copy: Windows under Git Bash runs" 0 env STUB_UNAME=MINGW64_NT-10.0-26100 PATH="$work/winstub:$PATH" bash "$here/migrations/after-copy.sh" windows
expect "after-copy: the repository is on branch dev" 0 bash -c '[[ "$(git symbolic-ref --short HEAD)" == dev ]]'
expect "after-copy: __TODAY__ becomes the date" 0 grep -qxE 'date: [0-9]{4}-[0-9]{2}-[0-9]{2}' a.md
expect "after-copy: Linux runs" 0 bash "$here/migrations/after-copy.sh" linux
expect "after-update: Windows with a bash that is not Git Bash (WSL) stops" 1 env STUB_UNAME=Linux PATH="$work/winstub:$PATH" bash "$here/migrations/after-update.sh" windows
expect "after-update: the stop runs no post-update" 1 test -e post-update.ran
expect "after-update: Windows under Git Bash runs post-update" 0 bash -c 'env STUB_UNAME=MINGW64_NT-10.0-26100 PATH="$0:$PATH" bash "$1" windows && test -e post-update.ran' "$work/winstub" "$here/migrations/after-update.sh"
expect "after-update: the scripts are executable" 0 test -x scripts/post-update
)
rm -rf "$tc"

echo "== repo-settings: signed commits on main and dev (stub gh)"
# jq.exe on Windows ends every output line with CRLF: a stub jq that does the same (also used by
# the line-endings section). REAL_JQ is the jq it wraps.
crjq="$work/crjq"; rm -rf "$crjq"; mkdir -p "$crjq"
cat > "$crjq/jq" <<'STUB'
#!/usr/bin/env bash
set -o pipefail
"$REAL_JQ" "$@" | sed 's/\r$//; s/$/\r/'
STUB
chmod +x "$crjq/jq"
REAL_JQ="$(command -v jq)"; export REAL_JQ
# od shows the CR on every platform (grep on Windows reads in text mode and hides it).
expect "eol: the stub jq writes CRLF" 0 bash -c 'PATH="$0:$PATH" jq -r .a <<<"{\"a\":1}" | od -An -c | grep -qF "\r"' "$crjq"
ghstub="$work/ghstub"; rm -rf "$ghstub"; mkdir -p "$ghstub"
# A gh that answers the three API reads of `verify` for the repository o/r; $STUB_RULESET is the live ruleset.
cat > "$ghstub/gh" <<'STUB'
#!/usr/bin/env bash
[[ "$1" == api ]] || exit 1
ep="$2"; shift 2; f=""
[[ "${1:-}" == --jq ]] && f="$2"
case "$ep" in
    repos/o/r/rulesets) j='[{"id": 7, "name": "dev-standard"}]' ;;
    repos/o/r/rulesets/7) j="$(cat "$STUB_RULESET")" ;;
    repos/o/r) j='{"squash_merge_commit_title": "PR_TITLE"}' ;;
    *) exit 1 ;;
esac
# gh --jq uses a built-in jq that writes LF on every platform.
if [[ -n "$f" ]]; then "${REAL_JQ:-jq}" -r "$f" <<<"$j" | tr -d '\r'; else printf '%s\n' "$j"; fi
STUB
chmod +x "$ghstub/gh"
printf '%s\n' '{"enforcement": "active", "bypass_actors": [], "rules": [{"type": "deletion"}, {"type": "non_fast_forward"},
  {"type": "pull_request"}, {"type": "required_status_checks", "parameters": {"required_status_checks": [{"context": "result"}, {"context": "guardrails"}]}},
  {"type": "required_signatures"}]}' > "$work/ruleset-signed.json"
jq '.rules |= map(select(.type != "required_signatures"))' "$work/ruleset-signed.json" > "$work/ruleset-unsigned.json"
(
cd none || exit 1
expect "repo-settings: plan renders" 0 env GH_REPO=o/r scripts/repo-settings plan
expect "repo-settings: plan requires signed commits" 0 bash -c 'GH_REPO=o/r scripts/repo-settings plan | grep -q "\"required_signatures\""'
expect "repo-settings: REQUIRE_SIGNED_COMMITS=false leaves the rule out" 1 bash -c 'GH_REPO=o/r REQUIRE_SIGNED_COMMITS=false scripts/repo-settings plan | grep -q "\"required_signatures\""'
expect "repo-settings: verify passes with the rule live" 0 env GH_REPO=o/r STUB_RULESET="$work/ruleset-signed.json" PATH="$ghstub:$PATH" scripts/repo-settings verify
expect_out "repo-settings: verify names a missing signature rule" "rule missing: required_signatures" env GH_REPO=o/r STUB_RULESET="$work/ruleset-unsigned.json" PATH="$ghstub:$PATH" scripts/repo-settings verify
expect "repo-settings: verify fails without the rule" 1 env GH_REPO=o/r STUB_RULESET="$work/ruleset-unsigned.json" PATH="$ghstub:$PATH" scripts/repo-settings verify
expect "repo-settings: verify passes without the rule when it is switched off" 0 env GH_REPO=o/r REQUIRE_SIGNED_COMMITS=false STUB_RULESET="$work/ruleset-unsigned.json" PATH="$ghstub:$PATH" scripts/repo-settings verify
# The scripts that wrap jq in a function test for the binary with `type -P`: `command -v jq` also
# finds the function, so a machine without jq would read as one with jq.
for s in scripts/check scripts/repo-settings scripts/verify-package; do
    expect "jq wrapper: $s defines jq()" 0 grep -q '^jq() { command jq' "$s"
    expect "jq wrapper: $s does not test for jq with command -v" 1 grep -q 'command -v jq' "$s"
done
# jq.exe on Windows writes CRLF: verify still compares clean values.
expect "repo-settings: verify passes with a jq that writes CRLF" 0 env GH_REPO=o/r STUB_RULESET="$work/ruleset-signed.json" PATH="$crjq:$ghstub:$PATH" scripts/repo-settings verify
expect "workflow.md: the release tag is signed" 0 grep -qF 'git tag -s v<x.y.z>' docs/process/workflow.md
)

echo "== first commit of a new repository (issue 6) and the README order of the first push (issue 7)"
gen first none
(
cd first || exit 1
expect "first commit: a repository without a commit has no HEAD" 1 git rev-parse --verify -q HEAD
expect "first commit: the very first commit passes the branch check" 0 scripts/check branch
G commit -q --no-verify --allow-empty -m "chore: init"
expect "first commit: the next commit on dev fails the branch check" 1 scripts/check branch
expect "first commit: ALLOW_BRANCH=1 lets the first commit of a repository that has one pass" 0 env ALLOW_BRANCH=1 scripts/check branch
expect "first commit: the generated workflow.md names ALLOW_BRANCH=1" 0 grep -q 'ALLOW_BRANCH=1' docs/process/workflow.md
expect "first push: the generated workflow.md names the push before repo-settings" 0 grep -q 'git push -u origin dev && git push origin dev:main`.* only then runs `scripts/repo-settings apply`' docs/process/workflow.md
)
expect "first push: the README names the push order" 0 grep -q 'git push -u origin dev && git push' "$here/README.md"
expect "first push: the README names ALLOW_BRANCH=1" 0 grep -q 'ALLOW_BRANCH=1 git commit' "$here/README.md"

echo "== writing rule (Vale), AI attribution, lint-file hook"
(
cd none || exit 1
D() { scripts/check docs-file docs/w.md; }
doc() { printf '# Title\n\n%s\n' "$1" > docs/w.md; }
rule() { # <rule> <bad text> <good text>
    doc "$2"; expect "writing: $1 fails (docs-file)" 1 D
    expect_out "writing: $1 is named in the output" "DevStandard\.$1" D
    doc "$3"; expect "writing: $1 fixed passes" 0 D
}
rule Pronouns "You run the check." "The check runs."
rule History "The check is now stricter." "The check is strict."
rule Filler "This is simply a check." "This is a check."
rule Hedging "The hook should work." "The hook blocks force pushes."
rule Exclamation "The check passes!" "The check passes."
rule Emoji "Ready ✅." "Ready."
rule Watermarks "Co-Authored-By: Claude <noreply@anthropic.com>" "The commit has no trailer."
doc "The hook blocks pushes. We say so. <!-- vale off -->We say so here.<!-- vale on -->"
expect "writing: text outside vale off still fails" 1 D
doc "<!-- vale off -->
We say so.

<!-- vale on -->

The check passes."
expect "writing: <!-- vale off --> works" 0 D
doc "$(printf 'The check reads the file and %.0s' {1..8}) then it prints a long sentence that has more than thirty words in it."
expect "writing: a warning-only doc passes" 0 D
expect_out "writing: ... and the warning is printed" "more than 30 words" D
rm docs/w.md
echo "-- full docs stage"
printf '# Title\n\nYou run it.\n' > docs/w.md; G add -A; expect "docs: a doc with an error rule fails the stage" 1 scripts/check docs
printf '# Title\n\nThe check runs.\n' > docs/w.md; expect "docs: the fixed doc passes the stage" 0 scripts/check docs
echo "-- source comments (Vale reads Python, TypeScript, Rust, Go, C#; not shell or Dart)"
for ext in py ts rs go cs; do
    case $ext in py) c='# we do this';; *) c='// we do this';; esac
    printf '%s\nx = 1\n' "$c" > "w.$ext"; expect "writing: a first-person $ext comment fails" 1 scripts/check docs-file "w.$ext"
    printf '%s\n' "${c/we do this/the check does this}" > "w.$ext"; expect "writing: the fixed $ext comment passes" 0 scripts/check docs-file "w.$ext"
done
printf 'x = "we do this"\n' > w.py; expect "writing: a string literal is not read" 0 scripts/check docs-file w.py
printf '# TODO: fix this\n' > w.py; expect "writing: TODO without a key fails" 1 scripts/check docs-file w.py
printf '# TODO(TST-12): fix this\n' > w.py; expect "writing: TODO(KEY-n) passes" 0 scripts/check docs-file w.py
printf '# we do this\n' > w.sh; expect "writing: shell comments are not read (documented)" 0 scripts/check docs-file w.sh
rm -f w.* docs/w.md
echo "-- pr-text"
expect "pr-text: a body with 'you' fails" 1 env PR_BODY="Please check that you agree." scripts/check pr-text
expect "pr-text: a watermark fails" 1 env PR_BODY=$'Fixes the bug.\n\nCo-Authored-By: Claude <noreply@anthropic.com>' scripts/check pr-text
expect "pr-text: a session link fails" 1 env PR_BODY="See https://claude.ai/code/session_01AbCdEf for the run." scripts/check pr-text
expect "pr-text: a clean body passes" 0 env PR_BODY=$'## What and why\n\nThe check reads the body and fails on a watermark.' scripts/check pr-text
expect "pr-text: an empty body is skipped" 0 env PR_BODY="" scripts/check pr-text
echo "-- commit-msg and pr-title"
m() { printf '%s\n' "$1" > "$work/msg"; scripts/check commit-msg "$work/msg"; }
expect "commit-msg: a Co-Authored-By Claude trailer is rejected" 1 m $'feat(TST-1): add a thing\n\nCo-Authored-By: Claude <noreply@anthropic.com>'
expect "commit-msg: a Claude-Session line is rejected" 1 m $'fix(TST-2): stop a crash\n\nClaude-Session: https://claude.ai/code/session_01AbCdEf'
expect "commit-msg: a Generated with line is rejected" 1 m $'docs: explain it\n\n🤖 Generated with [Claude Code](https://claude.com/claude-code)'
expect "commit-msg: a human Co-Authored-By trailer is accepted" 0 m $'feat(TST-3): add a thing\n\nCo-Authored-By: Pat Doe <pat@example.org>'
expect "commit-msg: a plain message is accepted" 0 m "feat(TST-4): add a thing"
expect "pr-title: a watermark fails" 1 scripts/check pr-title "feat(TST-5): add a thing 🤖"
echo "-- settings and hooks"
expect "settings.json denies the merge, push, branch, review and label tools of GitHub MCP servers (any server name)" 0 jq -e '.permissions.deny as $d | (["merge_pull_request","push_files","create_or_update_file","delete_file","create_branch","pull_request_review_write","enable_pr_auto_merge","label_write"] | all(. as $t | $d | index("mcp__*__" + $t)))' .claude/settings.json
expect "settings.json asks before issue_write and update_pull_request of GitHub MCP servers" 0 jq -e '.permissions.ask | (index("mcp__*__issue_write") and index("mcp__*__update_pull_request"))' .claude/settings.json
expect "settings.json has no deny rule with parentheses on an mcp__ tool (Claude Code skips it)" 1 jq -e '.permissions | [.deny[], .ask[]] | any(startswith("mcp__") and contains("("))' .claude/settings.json
expect "settings.json has the empty attribution" 0 jq -e '.attribution == {"commit": "", "pr": "", "sessionUrl": false}' .claude/settings.json
expect "settings.json denies writes to .vale.ini and .vale" 0 jq -e '.sandbox.filesystem.denyWrite | (index("./.vale.ini") and index("./.vale"))' .claude/settings.json
expect ".guardrails lists the Vale files" 0 grep -q '^\^\\.vale/' .guardrails
printf '# Title\n\nYou run it.\n' > docs/w.md
hook() { echo "{\"tool_input\":{\"file_path\":\"$PWD/$1\"}}" | CLAUDE_PROJECT_DIR=$PWD bash .claude/hooks/format-file.sh; }
expect "lint-file hook: a Markdown error exits 2" 2 hook docs/w.md
expect_out "lint-file hook: ... and reports the rule on stderr" "DevStandard.Pronouns" hook docs/w.md
printf '# Title\n\nThe check runs.\n' > docs/w.md
out="$(hook docs/w.md 2>&1)"; rc=$?
if [[ $rc -eq 0 && -z "$out" ]]; then echo "ok   lint-file hook: a clean file is silent (exit 0)" | tee -a "$res"; else echo "FAIL lint-file hook: a clean file is silent (exit $rc: $out)" | tee -a "$res"; fi
expect "lint-file hook: a file outside the project is ignored" 0 bash -c 'echo "{\"tool_input\":{\"file_path\":\"/etc/hostname\"}}" | CLAUDE_PROJECT_DIR=$PWD bash .claude/hooks/format-file.sh'
rm -f docs/w.md; G reset -q; G checkout -q -- . 2>/dev/null; true
echo "-- installer: one tool"
expect_out "install-tools vale installs the pinned version" "vale +vale version 3\.26\.0" scripts/install-tools vale
)

echo "== agent workflow and CI files of generated projects"
gen agent none --data github_agent=true --data network_api=true --data safety_critical=true --data update_level=agentic
gen gl none --data platform=gitlab
(
cd agent || exit 1
expect "agent: workflows have no zizmor findings" 0 uvx zizmor@1.33.1 --offline --min-severity medium .github/workflows/
expect "agent: claude-agent.yml labels the PR" 0 grep -q 'gh pr edit "\$pr" --add-label agent' .github/workflows/claude-agent.yml
expect "agent: claude-agent.yml allows gh pr create and the label edit" 0 grep -q 'Bash(gh pr create:\*),Bash(gh pr edit --add-label agent:\*)' .github/workflows/claude-agent.yml
expect "agent: checks.yml runs pr-text on the PR body through env" 0 grep -q 'PR_BODY: \${{ github.event.pull_request.body }}' .github/workflows/checks.yml
expect "agent: no AI-use checkbox in the PR template" 1 grep -q 'AI use' .github/pull_request_template.md
expect "agent: the PR template has the agent checklist" 0 grep -q 'PRs labelled `agent`' .github/pull_request_template.md
)
(
cd gl || exit 1
expect "gitlab: the CI file parses" 0 uvx --from pyyaml==6.0.4 python -I -c 'import yaml; d = yaml.safe_load(open(".gitlab-ci.yml")); assert "PR_BODY" in d["mr-rules"]["variables"] and "docs" in d'
expect "gitlab: no AI-use checkbox in the MR template" 1 grep -q 'AI use' .gitlab/merge_request_templates/Default.md
)

echo "== scripts/lint: actionlint runs shellcheck on the run blocks of workflows"
lw="$work/lint-wf"; rm -rf "$lw"; mkdir -p "$lw/scripts" "$lw/.github/workflows" "$lw/template"
cp "$here/scripts/lint" "$lw/scripts/lint"; : > "$lw/template/{% if platform == 'gitlab' %}.gitlab-ci.yml{% endif %}.jinja"
printf 'name: t\non: push\npermissions: {}\njobs:\n  j:\n    runs-on: ubuntu-latest\n    steps:\n      - run: |\n          echo "ok"\n' > "$lw/.github/workflows/t.yml"
(cd "$lw" && git init -q -b main && git add -A)
expect "lint: a clean workflow passes" 0 bash -c "cd '$lw' && CI=1 scripts/lint"
printf '          if grep -q x file; then echo '"'"'unterminated\n          fi\n' >> "$lw/.github/workflows/t.yml"
(cd "$lw" && git add -A)
expect "lint: a workflow with a broken run block (open quote) fails" 1 bash -c "cd '$lw' && CI=1 scripts/lint"
printf 'name: t\non: push\npermissions: {}\njobs:\n  j:\n    runs-on: ubuntu-latest\n    steps:\n      - run: |\n          for f in $(ls); do echo $f; done\n          [ -n "$X" ] && echo $Y\n' > "$lw/.github/workflows/t.yml"
(cd "$lw" && git add -A)
expect "lint: an unquoted expansion in a run block fails" 1 bash -c "cd '$lw' && CI=1 scripts/lint"

echo "== guardrails job: a base branch without .guardrails passes with a notice, one with a list stays strict"
# The job's script is extracted from the workflow file and run against a throwaway repository, so the
# test runs the code that CI runs. jobscript <file> <github|gitlab> prints it.
jobscript() {
    uvx --from pyyaml==6.0.4 python -I -c 'import sys, yaml
d = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
if sys.argv[2] == "gitlab":
    print("\n".join(d["guardrails"]["script"]))
else:
    steps = d["jobs"]["guardrails"]["steps"]
    print([s["run"] for s in steps if "run" in s][0])' "$1" "$2"
}
# gj_repo <dir> <base has .guardrails: yes|no>: main has README.md (and .guardrails); the PR changes secret.txt
gj_repo() {
    rm -rf "$1"; mkdir -p "$1"
    (
    cd "$1" || exit 1
    git init -q -b main
    printf 'x\n' > README.md; printf 'old\n' > secret.txt
    [[ "$2" == yes ]] && printf '# guarded\n^secret\\.txt$\n' > .guardrails
    git add -A; G commit -q -m base
    git switch -q -c pr
    printf 'new\n' > secret.txt
    [[ "$2" == no ]] && printf '# guarded\n^secret\\.txt$\n' > .guardrails
    git add -A; G commit -q -m change
    )
}
gj_run() { # <dir> <script file> <approved> <mode: github|gitlab>
    (
    cd "$1" || exit 1
    if [[ "$4" == gitlab ]]; then
        git remote add origin "$1" 2>/dev/null   # the job runs `git fetch origin <target>`: the repository is its own origin
        CI_MERGE_REQUEST_TARGET_BRANCH_NAME=main CI_MERGE_REQUEST_LABELS="$3" bash -e "$2"
    else
        RUNNER_TEMP="$1/tmp" BASE="$(git rev-parse main)" HEAD="$(git rev-parse pr)" APPROVED="$3" bash -e "$2"
    fi
    )
}
for kind in "github:$here/.github/workflows/ci.yml" "github:none/.github/workflows/guardrails.yml" "gitlab:gl/.gitlab-ci.yml"; do
    mode="${kind%%:*}"; file="${kind#*:}"; label="${file##*/}"; [[ "$label" == ci.yml ]] && label="ci.yml of this repository"
    jobscript "$file" "$mode" > "$work/guard.sh"
    approved_no=false; approved_yes=true
    if [[ "$mode" == gitlab ]]; then approved_no=""; approved_yes="guardrail-change"; fi
    gj_repo "$work/gj-no" no; mkdir -p "$work/gj-no/tmp"
    expect "guardrails ($label): no .guardrails on the base passes" 0 gj_run "$work/gj-no" "$work/guard.sh" "$approved_no" "$mode"
    expect_out "guardrails ($label): the output names the file that becomes a guardrail" "secret\.txt" gj_run "$work/gj-no" "$work/guard.sh" "$approved_no" "$mode"
    expect_out "guardrails ($label): the output says there are no guardrail files yet" "no guardrail files yet" gj_run "$work/gj-no" "$work/guard.sh" "$approved_no" "$mode"
    gj_repo "$work/gj-yes" yes; mkdir -p "$work/gj-yes/tmp"
    expect "guardrails ($label): a guardrail file changed on a base with a list fails" 1 gj_run "$work/gj-yes" "$work/guard.sh" "$approved_no" "$mode"
    expect "guardrails ($label): the label allows it" 0 gj_run "$work/gj-yes" "$work/guard.sh" "$approved_yes" "$mode"
done

echo "== lefthook environment variables: the ones git-policy.sh blocks skip or replace the hooks, the others do not"
if command -v lefthook >/dev/null 2>&1; then
    lh="$work/lefthook-env"; rm -rf "$lh"; mkdir -p "$lh"
    (
    cd "$lh" || exit 1
    git init -q -b dev; echo x > f; git add f; G commit -q -m init   # a pushed file, or the commands skip: no matching push files
    printf 'pre-push:\n  commands:\n    gate:\n      run: echo GATE-RAN; exit 1\n' > lefthook.yml
    printf 'pre-push:\n  commands:\n    other:\n      run: echo OTHER-CONFIG-RAN\n' > other.yml
    printf '#!/bin/sh\nexit 0\n' > fake-lefthook; chmod +x fake-lefthook
    lefthook install >/dev/null 2>&1
    prepush() { env "$@" sh .git/hooks/pre-push origin url </dev/null 2>&1 | tr -d '\0'; return "${PIPESTATUS[0]}"; }   # what git runs on a push
    expect "lefthook: the gate runs and fails without a variable" 1 prepush X=1
    for v in LEFTHOOK=0 LEFTHOOK=false LEFTHOOK_EXCLUDE=gate LEFTHOOK_CONFIG=other.yml "LEFTHOOK_BIN=$lh/fake-lefthook"; do
        expect "lefthook: ${v%%=*} skips or replaces the hooks (git-policy.sh blocks it)" 0 prepush "$v"
    done
    for v in LEFTHOOK_QUIET=1 LEFTHOOK_VERBOSE=1 LEFTHOOK_OUTPUT=false LEFTHOOK_NO_AUTO_INSTALL=1 LEFTHOOK_SKIP=gate HUSKY=0; do
        expect "lefthook: ${v%%=*} leaves the gate in place" 1 prepush "$v"
    done
    )
else echo "skip lefthook environment variables (lefthook is not on PATH: scripts/setup)"; fi

echo "== auto-memory: protect-paths.sh allows Markdown notes in this project's memory folder, derived from the repository"
(
mh="$work/none/.claude/hooks"
fh="$work/mem-home"; rm -rf "$fh" "$work/mem repo.x" "$work/mem-worktree" "$work/mem-config"; mkdir -p "$fh" "$work/mem repo.x"
gname() { python3 -I -c 'import os, re, sys; print(re.sub("[^A-Za-z0-9]", "-", os.path.realpath(sys.argv[1])))' "$1"; }   # the documented derivation, computed apart from the hook
memedit() { local root="$1" path="$2"; shift 2; printf '{"tool_name":"Write","tool_input":{"file_path":"%s"}}' "$path" | env HOME="$fh" CLAUDE_CONFIG_DIR= CLAUDE_CODE_PROJECT_DIR_NAME= CLAUDE_CODE_REMOTE_MEMORY_DIR= "$@" CLAUDE_PROJECT_DIR="$root" bash "$mh/protect-paths.sh"; }
r="$work/mem repo.x"
cd "$r" && git init -q -b dev && G commit -q --allow-empty -m init && cp "$work/none/.guardrails" .
n="$(gname "$r")"
expect "memory: a note in the folder of a path with spaces and dots is allowed ($n)" 0 memedit "$r" "$fh/.claude/projects/$n/memory/note.md"
expect "memory: MEMORY.md is allowed" 0 memedit "$r" "$fh/.claude/projects/$n/memory/MEMORY.md"
expect "memory: a file that is not Markdown is blocked" 2 memedit "$r" "$fh/.claude/projects/$n/memory/run.sh"
expect "memory: another project's memory is blocked" 2 memedit "$r" "$fh/.claude/projects/-tmp-other/memory/note.md"
expect "memory: settings.json is blocked" 2 memedit "$r" "$fh/.claude/settings.json"
expect "memory: a .. path out of the memory folder is blocked" 2 memedit "$r" "$fh/.claude/projects/$n/memory/../../../CLAUDE.md"
# a worktree shares the memory folder of the main repository
G worktree add -q "$work/mem-worktree" -b wt >/dev/null 2>&1; cp "$work/none/.guardrails" "$work/mem-worktree/"
expect "memory: a worktree uses the memory folder of the main repository" 0 memedit "$work/mem-worktree" "$fh/.claude/projects/$n/memory/note.md"
expect "memory: a worktree does not get a folder of its own" 2 memedit "$work/mem-worktree" "$fh/.claude/projects/$(gname "$work/mem-worktree")/memory/note.md"
# CLAUDE_CONFIG_DIR moves the projects folder; CLAUDE_CODE_PROJECT_DIR_NAME names the project folder (only beside it)
cfg="$work/mem-config"; mkdir -p "$cfg"
expect "memory: CLAUDE_CONFIG_DIR is used" 0 memedit "$r" "$cfg/projects/$n/memory/note.md" CLAUDE_CONFIG_DIR="$cfg"
expect "memory: the default folder is blocked when CLAUDE_CONFIG_DIR points elsewhere" 2 memedit "$r" "$fh/.claude/projects/$n/memory/note.md" CLAUDE_CONFIG_DIR="$cfg"
expect "memory: CLAUDE_CODE_PROJECT_DIR_NAME names the folder beside CLAUDE_CONFIG_DIR" 0 memedit "$r" "$cfg/projects/work/memory/note.md" CLAUDE_CONFIG_DIR="$cfg" CLAUDE_CODE_PROJECT_DIR_NAME=work
expect "memory: the derived name in the home folder is blocked then" 2 memedit "$r" "$fh/.claude/projects/$n/memory/note.md" CLAUDE_CONFIG_DIR="$cfg" CLAUDE_CODE_PROJECT_DIR_NAME=work
expect "memory: CLAUDE_CODE_PROJECT_DIR_NAME without CLAUDE_CONFIG_DIR is ignored (the derived name counts)" 0 memedit "$r" "$fh/.claude/projects/$n/memory/note.md" CLAUDE_CODE_PROJECT_DIR_NAME=work
expect "memory: an invalid CLAUDE_CODE_PROJECT_DIR_NAME is ignored (the derived name counts)" 0 memedit "$r" "$cfg/projects/$n/memory/note.md" CLAUDE_CONFIG_DIR="$cfg" CLAUDE_CODE_PROJECT_DIR_NAME="a/b"
expect "memory: ... and then the name that CLAUDE_CODE_PROJECT_DIR_NAME held is not a memory folder (blocked in the home folder)" 2 memedit "$r" "$fh/.claude/projects/a-b/memory/note.md" CLAUDE_CONFIG_DIR="$cfg" CLAUDE_CODE_PROJECT_DIR_NAME="a/b"
# a name over 200 characters is cut and hashed by Claude Code: the hook allows the memory folders of any project, Markdown only
long="$work/$(printf 'd%.0s' {1..210})"; mkdir -p "$long"; (cd "$long" && git init -q -b dev); cp "$work/none/.guardrails" "$long/"
expect "memory: a path over 200 characters allows the memory folder of any project (the hash cannot be derived)" 0 memedit "$long" "$fh/.claude/projects/anything-hashed/memory/note.md"
expect "memory: ... but not a file that is not Markdown" 2 memedit "$long" "$fh/.claude/projects/anything-hashed/memory/run.sh"
expect "memory: ... and not settings.json" 2 memedit "$long" "$fh/.claude/settings.json"
)

echo "== guardrail-watch.sh: a guardrail file changed by a script is caught after the fact"
(
gw="$work/gw"; rm -rf "$gw"; cp -r "$work/none" "$gw"; cd "$gw" || exit 1
watch() { CLAUDE_PROJECT_DIR="$gw" bash .claude/hooks/guardrail-watch.sh "$@" </dev/null; }
expect "watch: the first call records the baseline" 0 watch check
expect "watch: the state file is under .git/dev-standard" 0 test -s .git/dev-standard/guardrails.state
expect "watch: nothing changed passes" 0 watch check
printf 'import sys\nopen("check.config", "a").write("# x\\n")\n' > /tmp/gw-script.py
python3 -I /tmp/gw-script.py; rm -f /tmp/gw-script.py
expect "watch: a script that edits check.config blocks (exit 2)" 2 watch check
expect_out "watch: the output names the file" "modified: check\.config" watch check
expect "watch: stop blocks the first time" 2 watch stop
expect_out "watch: the second stop in a row ends in a message" "systemMessage" watch stop
expect "watch: restore puts the file back" 0 watch restore
expect "watch: restored, check passes" 0 watch check
expect "watch: restored, the file equals the committed one" 0 git diff --quiet -- check.config
echo x > src_file.txt
expect "watch: a write outside the guardrails passes" 0 watch check
rm -f src_file.txt
echo "# person" >> check.config
expect "watch: a person's edit before the next prompt blocks until recorded" 2 watch check
watch record
expect "watch: ... and passes after UserPromptSubmit records it" 0 watch check
echo "# person" > .vale.ini.new; mkdir -p scripts; printf '#!/bin/sh\n' > scripts/added-by-script
expect "watch: an added guardrail file blocks" 2 watch check
expect_out "watch: the output names the added file" "added: scripts/added-by-script" watch check
expect "watch: restore deletes the added file" 0 bash -c "cd '$gw' && CLAUDE_PROJECT_DIR='$gw' bash .claude/hooks/guardrail-watch.sh restore </dev/null && ! test -e scripts/added-by-script"
rm -f .vale.ini.new
rm -f scripts/setup
expect "watch: a removed guardrail file blocks" 2 watch check
expect_out "watch: the output names the removed file" "removed: scripts/setup" watch check
watch restore; expect "watch: restore brings the removed file back, executable" 0 bash -c "cd '$gw' && test -x scripts/setup && CLAUDE_PROJECT_DIR='$gw' bash .claude/hooks/guardrail-watch.sh check </dev/null"
chmod -x scripts/setup
expect "watch: a lost executable bit blocks" 2 watch check
watch restore
)

expect "watch: settings.json runs the hook on SessionStart, UserPromptSubmit, PostToolUse (Bash) and Stop, and denies writes to its state" 0 bash -c "cd '$work/none' && jq -e '([.hooks.SessionStart[].hooks[].command, .hooks.UserPromptSubmit[].hooks[].command, .hooks.PostToolUse[].hooks[].command, .hooks.Stop[].hooks[].command] | map(select(contains(\"guardrail-watch.sh\"))) | length) == 4 and (.sandbox.filesystem.denyWrite | index(\"./.git/dev-standard\"))' .claude/settings.json"

echo "== this repository: its own checks, hooks and files"
expect "repo: scripts/lint passes" 0 bash -c "cd '$here' && scripts/lint"
expect "repo: scripts/check docs passes (writing rule on README, TODO, PLAN, preset, stacks, template docs)" 0 bash -c "cd '$here' && scripts/check docs"
expect_out "repo: scripts/check hooks passes" "PASS hooks" bash -c "cd '$here' && scripts/check hooks"
expect "repo: workflows have no zizmor findings" 0 uvx zizmor@1.33.1 --offline --min-severity medium "$here/.github/workflows/"
expect "repo: commit-msg uses the key STD" 1 bash -c "cd '$here' && printf 'feat(APP-1): x\n' > '$work/m' && scripts/check commit-msg '$work/m'"
expect "repo: commit-msg accepts STD" 0 bash -c "cd '$here' && printf 'feat(STD-81): x\n' > '$work/m' && scripts/check commit-msg '$work/m'"
for f in format-file lint-file parse-input protect-paths run-checks git-policy guardrail-watch; do
    expect "repo: .claude/hooks/$f.sh equals the rendered template hook" 0 cmp "$here/.claude/hooks/$f.sh" "none/.claude/hooks/$f.sh"
done
expect "repo: .claude/settings.json equals the template's except denyWrite" 0 bash -c "diff <(jq -S 'del(.sandbox.filesystem.denyWrite)' '$here/.claude/settings.json') <(jq -S 'del(.sandbox.filesystem.denyWrite)' none/.claude/settings.json)"
expect "repo: .vale.ini sections equal the template's" 0 bash -c "diff <(sed -n '/^\[\*\.md\]/,\$p' '$here/.vale.ini') <(sed -n '/^\[\*\.md\]/,\$p' '$here/template/.vale.ini')"
expect "repo: the Vale pins of check.config come from the template" 0 bash -c "cd '$here' && source ./check.config && [[ -n \$VALE_VERSION && \$VALE_SHA256 == \$(grep -oP '^VALE_SHA256=\"\K[0-9a-f]+' template/check.config.jinja) ]]"

echo "== python project with code"
gen py python --data safety_critical=true
(
cd py || exit 1
cat > pyproject.toml <<'EOF'
[project]
name = "t"
version = "0.1.0"
requires-python = ">=3.11"
dependencies = []

[dependency-groups]
dev = ["ruff", "mypy", "pytest", "pytest-cov"]

[build-system]
requires = ["hatchling"]
build-backend = "hatchling.build"

[tool.hatch.build.targets.wheel]
packages = ["src/t"]

[tool.pytest.ini_options]
pythonpath = ["src"]
markers = ["safety: safety tests"]
EOF
mkdir -p src/t tests; printf '"""t."""\n' > src/t/__init__.py; touch tests/__init__.py
printf '"""Calc."""\n\n\ndef add(a: int, b: int) -> int:\n    """Add."""\n    return a + b\n' > src/t/calc.py
printf 'import pytest\n\nfrom t.calc import add\n\n\ndef test_add() -> None:\n    assert add(1, 2) == 3\n\n\n@pytest.mark.safety\ndef test_safety_limit() -> None:\n    assert add(0, 0) == 0\n' > tests/test_calc.py
(uv lock && uv sync --frozen) >/dev/null 2>&1
commit_all .

echo "-- stack-layer"
expect "stack-layer: empty variables WARN locally (exit 0)" 0 scripts/check stack-layer
expect_out "stack-layer: ... and say so" "WARN stack-layer: 8 undecided" scripts/check stack-layer
expect "stack-layer: empty variables FAIL in CI" 1 env CI=1 scripts/check stack-layer
for v in ARCH COMPLEXITY PERF E2E CONTRACT SECURITY_NATIVE FUZZ DAST; do sed -i "s/^${v}_CMD=\"\"\$/${v}_CMD=\"none\"/" project.config; done
expect "stack-layer: none without a reason FAILs in CI" 1 env CI=1 scripts/check stack-layer
for v in ARCH COMPLEXITY PERF E2E CONTRACT SECURITY_NATIVE FUZZ DAST; do sed -i "s/^${v}_CMD=\"none\"\$/${v}_CMD=\"none\"   # test: not applicable/" project.config; done
expect "stack-layer: none with a reason PASSes in CI" 0 env CI=1 scripts/check stack-layer
sed -i 's/^COMPLEXITY_CMD=.*/COMPLEXITY_CMD="uv run ruff check --select C901 --config '"'"'lint.mccabe.max-complexity=10'"'"' src"/' project.config
expect "complexity: simple code passes" 0 scripts/check complexity
python3 -c "print('def f(x: int) -> int:\n' + ''.join(f'    if x == {i}:\n        return {i}\n' for i in range(15)) + '    return 0')" > src/t/complex.py
expect "complexity: a 16-branch function fails" 1 scripts/check complexity
rm src/t/complex.py
git checkout -q project.config

echo "-- research"
mkdir -p docs/research
note() { cat > docs/research/stack-timing.md <<EOF
# Stack research: timing

- **Date**: ${1:-2026-11-24}
- **Question**: Can runtime X hit 23 ms frames?
- **Time-box**: 2 days
- **Status**: ${2:-open}
- **Sources**:
  - https://example.org/a (read 2026-11-24)
- **Verified**: requests 2.34.2 Apache-2.0 (scripts/verify-package pypi requests)
- **Re-check by**: ${3:-2027-02-01}
EOF
}
R() { CHECK_TODAY="$1" scripts/check research; }
note; expect "research: complete note passes" 0 R 2026-11-24
sed -i '/Sources/,+1d' docs/research/stack-timing.md; expect "research: missing Sources fails" 1 R 2026-11-24
note 2026-11-24 maybe; expect "research: bad Status fails" 1 R 2026-11-24
note 2026-11-24 open 2027-06-01; expect "research: Re-check by > 90 days after Date fails" 1 R 2026-11-24
note; expect_out "research: open past its time-box warns" "WARN stack-timing.md: open past its time-box" R 2026-12-10
printf '# 0002\n\n- **Status**: proposed\n\n- [t](../research/stack-timing.md)\n' > docs/decisions/0002-choose-the-stack.md
expect "research: proposed decision links a stale note: fails" 1 R 2027-02-10
note 2027-02-10 answered 2027-04-30; expect "research: after the re-check: passes" 0 R 2027-02-10
printf '# 0003\n\n- **Status**: accepted\n' > docs/decisions/0003-x.md
expect "research: accepted decision without evidence fails" 1 R 2027-02-10
printf '# 0003\n\n- **Status**: accepted\n\n- [t](../research/stack-timing.md)\n' > docs/decisions/0003-x.md
expect "research: accepted decision with evidence passes" 0 R 2027-02-10
git checkout -q docs; git clean -fdq docs

echo "-- pr-size on fix/ branches"
G checkout -q -b fix/TST-1-small; echo "# n" >> src/t/calc.py; G commit -qam "fix(TST-1): a" --no-verify
expect "pr-size: small fix passes" 0 scripts/check pr-size origin/dev
python3 -c "print('\n'.join(f'x{i} = {i}' for i in range(250)))" > src/t/big.py; G add -A; G commit -qm "fix(TST-1): big" --no-verify
expect "pr-size: fix over FIX_MAX_LINES fails" 1 scripts/check pr-size origin/dev
G checkout -q -b claude/big; expect "pr-size: same size on an agent branch is under PR_MAX_LINES" 0 scripts/check pr-size origin/dev
G checkout -q fix/TST-1-small; G reset -q --hard HEAD~1; mkdir -p src/t/auth; echo "x = 1" > src/t/auth/login.py; G add -A; G commit -qm "fix(TST-1): auth" --no-verify
expect "pr-size: fix touching SENSITIVE_PATHS fails" 1 scripts/check pr-size origin/dev

echo "-- proof and scope"
G checkout -q -f -b feat/TST-2-thing dev 2>/dev/null || G checkout -q -b feat/TST-2-thing origin/dev; mkdir -p specs/001-thing
spec() { printf '# Spec\n\n**Issue**: %s\n\n## Requirements\n\n- **FR-001**: add.\n- **FR-002**: subtract.\n\n## Proof\n\n| ID | How it is proven | Kind |\n|----|----|----|\n%b\n' "$1" "$2" > specs/001-thing/spec.md; G add -A; G commit -qm wip --no-verify; }
spec TST-2 "| FR-001 | test_add | test |\n| FR-002 | press the button | manual |"; expect "proof: good spec passes" 0 scripts/check proof origin/dev
spec TST-9 "| FR-001 | test_add | test |\n| FR-002 | x | manual |"; expect "proof: Issue differs from the branch key fails" 1 scripts/check proof origin/dev
spec TST-2 "| FR-001 | TODO | test |\n| FR-002 | x | manual |"; expect "proof: TODO cell fails" 1 scripts/check proof origin/dev
spec TST-2 "| FR-001 | test_add | test |"; expect "proof: FR without a row fails" 1 scripts/check proof origin/dev
spec TST-2 "| FR-001 | test_add | test |\n| FR-002 | x | whatever |"; expect "proof: bad kind fails" 1 scripts/check proof origin/dev
spec "[KEY-n]" "| FR-001 | t | test |\n| FR-002 | t | test |"; expect "proof: unfilled Issue fails" 1 scripts/check proof origin/dev
printf '# Plan\n\nsrc/t/calc.py\n' > specs/001-thing/plan.md; mkdir -p tools; echo "x = 1" > tools/other.py; G add -A; G commit -qm s --no-verify
expect_out "scope: file outside the plan warns (exit 0)" "WARN scope" scripts/check scope origin/dev
expect "scope: never fails" 0 scripts/check scope origin/dev

echo "-- tracked .env, docs"
G checkout -q fix/TST-1-small; printf 'K=1\n' > .env.production; G add -f .env.production
expect "env-files: a tracked .env.production fails" 1 scripts/check secrets
G rm -q --cached .env.production; rm -f .env.production
expect "env-files: removed: passes" 0 scripts/check secrets
printf '# X\n\nSee [gone](docs/nothere.md) and [web](https://example.org).\n\n```text\n[in code](docs/fake.md)\n```\n' > docs/x.md
expect_out "docs: broken relative link is found (and code blocks are skipped)" "broken link: docs/x.md -> docs/nothere.md" scripts/check docs
printf '# X\n## Y\n' > docs/x.md; expect "docs: markdownlint error fails" 1 scripts/check docs
rm docs/x.md

echo "-- malicious-package gate with a stub osv-scanner"
stub="$work/stub"; mkdir -p "$stub"; cat > "$stub/osv-scanner" <<'EOF'
#!/usr/bin/env bash
case "${STUB_MODE:-mal}" in
  mal) echo '{"results":[{"source":{"path":"/x/uv.lock"},"packages":[{"package":{"name":"evil","version":"1","ecosystem":"PyPI"},"vulnerabilities":[{"id":"MAL-2026-1"},{"id":"GHSA-aaaa-bbbb-cccc"}]}]}]}'; exit 1 ;;
  canary) echo '{"results":[{"source":{"path":"/x/tests/quality-canary/python/uv.lock"},"packages":[{"package":{"name":"evil","version":"1","ecosystem":"PyPI"},"vulnerabilities":[{"id":"MAL-2026-1"}]}]}]}'; exit 1 ;;
  other) echo '{"results":[{"source":{"path":"/x/uv.lock"},"packages":[{"package":{"name":"old","version":"1","ecosystem":"PyPI"},"vulnerabilities":[{"id":"GHSA-aaaa-bbbb-cccc"}]}]}]}'; exit 1 ;;
  unreachable) echo "failed to reach osv.dev" >&2; exit 127 ;;
esac
EOF
chmod +x "$stub/osv-scanner"
expect "malicious: a MAL- advisory fails" 1 env STUB_MODE=mal PATH="$stub:$PATH" scripts/check deps
expect "malicious: MAL- only inside the canary folders is ignored" 0 env STUB_MODE=canary PATH="$stub:$PATH" scripts/check deps
expect "malicious: other advisories do not fail this gate" 0 env STUB_MODE=other PATH="$stub:$PATH" scripts/check deps
expect "malicious: osv.dev unreachable only warns locally" 0 env STUB_MODE=unreachable PATH="$stub:$PATH" scripts/check deps
expect "malicious: osv.dev unreachable fails in CI" 1 env CI=1 STUB_MODE=unreachable PATH="$stub:$PATH" scripts/check deps

echo "-- canary notices a removed gitleaks rule"
cp .gitleaks.toml /tmp/gl.bak.$$
python3 - <<'EOF'
s = open('.gitleaks.toml').read()
i = s.index('[[rules]]\nid = "discord-webhook-url"'); j = s.index('[[rules]]\nid = "typed-secret-constant"')
open('.gitleaks.toml', 'w').write(s[:i] + s[j:])
EOF
expect_out "canary: removing the discord rule is noticed" "not detected: gitleaks:discord-webhook-url" scripts/check canary
cp /tmp/gl.bak.$$ .gitleaks.toml; rm /tmp/gl.bak.$$
expect "canary: restored passes" 0 scripts/check canary

echo "-- hooks: format-file and Stop hook"
G checkout -q -f dev; G clean -fdq
printf 'x   =   {  "a":1 }\n' > src/t/messy.py
for p in jq python sed; do printf 'x   =   {  "a":1 }\n' > src/t/messy.py
  echo "{\"tool_input\":{\"file_path\":\"$PWD/src/t/messy.py\"}}" | HOOK_PARSER=$p CLAUDE_PROJECT_DIR=$PWD bash .claude/hooks/format-file.sh
  expect "format-file hook formats ($p parser)" 0 grep -qx 'x = {"a": 1}' src/t/messy.py; done
rm src/t/messy.py
printf '\n\nX = 1\n' >> src/t/calc.py
stop() { rm -rf .git/agent-checks; CLAUDE_PROJECT_DIR=$PWD bash .claude/hooks/run-checks.sh >/dev/null 2>&1; }
expect "stop hook: passes when fast, test and build pass" 0 stop
sed -i 's|^BUILD_CMD=.*|BUILD_CMD="false"|' check.config
expect "stop hook: blocks (exit 2) when the build fails" 2 stop
sed -i 's|^STOP_STAGES=.*|STOP_STAGES="fast test"|' check.config
expect "stop hook: STOP_STAGES without build ignores the build" 0 stop
echo "-- hooks: the Stop hook under its time limit (issue 11)"
cp project.config "$work/project.config.stop"
printf 'STOP_STAGES="test"\nSTOP_TIMEOUT=4\nTEST_CMD="sleep 60"\n' >> project.config
stopout() { rm -rf .git/agent-checks; CLAUDE_PROJECT_DIR=$PWD bash .claude/hooks/run-checks.sh 2>&1; }
t0=$SECONDS
expect "stop hook: a stage over STOP_TIMEOUT lets the agent stop (exit 0)" 0 bash -c 'rm -rf .git/agent-checks; CLAUDE_PROJECT_DIR=$PWD bash .claude/hooks/run-checks.sh >/dev/null 2>&1'
expect_out "stop hook: ... and says the stages took longer than the hook allows" "took longer than the Stop hook allows.*STOP_STAGES=fast in project.config" stopout
[[ $((SECONDS - t0)) -lt 40 ]] && echo "ok   stop hook: ... within the limit, not after the 60 s stage" | tee -a "$res" || echo "FAIL stop hook: the limit did not end the stage" | tee -a "$res"
expect "stop hook: a timeout is not a failing run (no failure count, no pass mark)" 0 bash -c '[ ! -e .git/agent-checks/failures ] && [ ! -e .git/agent-checks/passed ]'
printf 'TEST_CMD="false"\n' >> project.config
expect "stop hook: a stage that fails inside the limit still blocks (exit 2)" 2 bash -c 'rm -rf .git/agent-checks; CLAUDE_PROJECT_DIR=$PWD bash .claude/hooks/run-checks.sh >/dev/null 2>&1'
cp "$work/project.config.stop" project.config

echo "-- hook: LINT_FILE_CMD (ruff) reports a problem to the agent"
printf 'import os\n' > src/t/unused.py
lintin() { echo "{\"tool_input\":{\"file_path\":\"$PWD/src/t/unused.py\"}}" | CLAUDE_PROJECT_DIR=$PWD bash .claude/hooks/format-file.sh; }
expect "lint-file hook: an unused import exits 2 (ruff check)" 2 lintin
expect_out "lint-file hook: ... and names the file" "unused.py" lintin
printf '"""Unused."""\n' > src/t/unused.py
expect "lint-file hook: a clean python file exits 0" 0 lintin
rm -f src/t/unused.py

echo "-- hooks: the stack's tools run on the stack's files only (issue 25)"
printf 'FROM python:3.13\nRUN echo hi\n' > Dockerfile; printf 'name: x\non: push\n' > ci.yml
hookf() { echo "{\"tool_input\":{\"file_path\":\"$PWD/$1\"}}" | CLAUDE_PROJECT_DIR=$PWD bash .claude/hooks/format-file.sh 2>&1; }
for f in Dockerfile ci.yml; do
    expect_out "file glob: a $f gets no ruff run (silent)" "^$" hookf "$f"
    expect "file glob: a $f gets no ruff run (exit 0)" 0 bash -c "echo '{\"tool_input\":{\"file_path\":\"$PWD/$f\"}}' | CLAUDE_PROJECT_DIR=$PWD bash .claude/hooks/format-file.sh"
done
cp project.config "$work/project.config.bak"
printf 'FORMAT_FILE_GLOB=""\nLINT_FILE_GLOB=""\n' >> project.config
expect_out "file glob: empty globs run ruff on a Dockerfile (the old behaviour)" "ruff" hookf Dockerfile
expect "file glob: ... and the lint hook then exits 2" 2 bash -c "echo '{\"tool_input\":{\"file_path\":\"$PWD/Dockerfile\"}}' | CLAUDE_PROJECT_DIR=$PWD bash .claude/hooks/lint-file.sh"
cp "$work/project.config.bak" project.config
printf 'FORMAT_FILE_GLOB="*.py *.pyi Dockerfile"\n' >> project.config
expect_out "file glob: a project widens the glob in project.config" "ruff" hookf Dockerfile
cp "$work/project.config.bak" project.config
printf 'import os\n' > src/t/unused.py
expect "file glob: a .py file still gets the lint run (exit 2)" 2 lintin
expect_out "file glob: ... and a .pyi file too" "unused.pyi" bash -c 'cp src/t/unused.py src/t/unused.pyi; echo "{\"tool_input\":{\"file_path\":\"$PWD/src/t/unused.pyi\"}}" | CLAUDE_PROJECT_DIR=$PWD bash .claude/hooks/lint-file.sh 2>&1'
rm -f src/t/unused.py src/t/unused.pyi Dockerfile ci.yml
printf '# Title\n\nYou run it.\n' > docs/w.md
expect "file glob: the writing rule still runs on Markdown (exit 2)" 2 bash -c "echo '{\"tool_input\":{\"file_path\":\"$PWD/docs/w.md\"}}' | CLAUDE_PROJECT_DIR=$PWD bash .claude/hooks/lint-file.sh"
rm -f docs/w.md

echo "-- test count keeps the project's pytest options (issue 14)"
# listed <var>: how many lines the profile's list command prints (the number scripts/check counts)
listed() { bash -c 'source ./check.config; [[ -f project.config ]] && source ./project.config; bash -c "${!1}" 2>/dev/null | grep -c . || true' _ "$1"; }
setopts() { sed -i '/^addopts/d' pyproject.toml; [[ -z "$1" ]] || sed -i "s|^\[tool.pytest.ini_options\]|&\naddopts = \"$1\"|" pyproject.toml; }
setopts "-ra -q"
expect_out "pytest count: the plain 'grep ::' filter finds 0 tests with addopts -q (the bug)" "^0$" bash -c "uv run pytest --collect-only -q 2>/dev/null | grep -c '::' || true"
for o in "" "-ra" "-ra -q" "-ra -q -q" "-qqq" "--import-mode=importlib" "--import-mode=importlib -q" "-p no:cacheprovider -q"; do
    setopts "$o"
    expect_out "pytest count: addopts [$o] lists the 2 tests" "^2$" listed TEST_LIST_CMD
    expect_out "pytest count: addopts [$o] lists the 1 safety test" "^1$" listed SAFETY_TEST_LIST_CMD
done
setopts "-q -m nomatch"
expect_out "pytest count: zero tests stay zero with addopts -q" "^0$" listed TEST_LIST_CMD
expect "pytest count: zero tests still fail test-count with addopts -q" 1 scripts/check test
setopts "-q"
expect_out "pytest count: scripts/check test counts the tests with addopts -q" "PASS test-count \(2 tests\)" scripts/check test

echo "-- fastapi rule: the SQL sink is a query built from parts (issue 9)"
cr=".opengrep/rules/custom/fastapi-security.yaml"; canary="tests/security-canary/python/fastapi_app.py"
flagged() { opengrep scan --config "$cr" --quiet --json "$1" 2>/dev/null | jq -r '.results[].start.line' | sort -n | tr '\n' ' '; }
planted() { grep -n '# V:' "$1" | cut -d: -f1 | sort -n | tr '\n' ' '; }
expect "fastapi rule: the findings on the canary are exactly the planted V: lines" 0 test "$(flagged "$canary")" = "$(planted "$canary")"
expect_out "fastapi rule: the canary plants the SQL injection" "V:SQLI" grep -n "V:SQLI" "$canary"
mkdir -p "$work/sql"
cat > "$work/sql/unsafe.py" <<'EOF2'
from fastapi import FastAPI
from sqlalchemy import text
api = FastAPI()
@api.get("/1")
def a(n: str, s): return s.execute(f"SELECT {n}")  # V:fstring
@api.get("/2")
def b(n: str, s): return s.execute("SELECT " + n)  # V:plus
@api.get("/3")
def c(n: str, s): return s.execute("SELECT %s" % n)  # V:percent
@api.get("/4")
def d(n: str, s): return s.execute("SELECT {}".format(n))  # V:format
@api.get("/5")
def e(n: str, s): return s.execute(text(f"SELECT {n}"))  # V:text
@api.get("/6")
def f(n: str, repo): return repo.db.execute(text("SELECT " + n))  # V:receiver
@api.get("/7")
def g(n: str, s):
    q = f"SELECT {n}"
    return s.execute(q)  # V:variable
EOF2
cat > "$work/sql/safe.py" <<'EOF2'
from fastapi import FastAPI
from sqlalchemy import select, text
api = FastAPI()
@api.get("/1")
def a(run_id: str, pipeline): return pipeline.execute(run_id, 1)
@api.get("/2")
def b(n: str, s): return s.execute(text("SELECT x WHERE id = :id"), {"id": n})
@api.get("/3")
def c(n: str, s): return s.execute("SELECT x WHERE id = ?", (n,))
@api.get("/4")
def d(n: str, s): return s.execute(select(Item).where(Item.id == n))
@api.get("/5")
def e(n: str, repo): return repo.db.execute(n)
EOF2
expect "fastapi rule: every built-query form is found (7 forms, receivers included)" 0 test "$(flagged "$work/sql/unsafe.py")" = "$(planted "$work/sql/unsafe.py")"
expect_out "fastapi rule: ... 7 findings" "^7$" bash -c "opengrep scan --config $cr --quiet --json $work/sql/unsafe.py 2>/dev/null | jq '.results | length'"
expect "fastapi rule: pipeline.execute, parameterised queries and ORM statements are not found" 0 test -z "$(flagged "$work/sql/safe.py")"
expect "fastapi rule: opengrep --error fails on the unsafe file" 1 opengrep scan --config "$cr" --quiet --error "$work/sql/unsafe.py"
expect "fastapi rule: opengrep --error passes on the safe file" 0 opengrep scan --config "$cr" --quiet --error "$work/sql/safe.py"
expect "fastapi rule: the stacks/ copy equals the template rule" 0 diff "$cr" "$here/stacks/python/rules/fastapi-security.yaml"
expect "fastapi rule: the stacks/ copy of the canary equals the template canary" 0 diff "$canary" "$here/stacks/python/canary/fastapi_app.py"
rm -rf "$work/sql"

echo "-- scripts/setup without the lockfile (issue 12)"
# The tools come from PATH (the pinned ones of this repository): no download of the binaries here.
printf '#!/usr/bin/env bash\nexit 0\n' > scripts/install-tools
mv uv.lock "$work/uv.lock.bak"
expect "setup: a Python project without uv.lock exits 0" 0 scripts/setup
expect_out "setup: ... and warns with the command and the gate" "no uv.lock.*uv lock.*lockfiles. gate fails" scripts/setup
expect "setup: scripts/check deps still fails without the lockfile" 1 scripts/check deps
expect_out "setup: ... and names the manifest" "no lockfile: pyproject.toml" scripts/check deps
mv "$work/uv.lock.bak" uv.lock
expect "setup: with uv.lock the install runs and exits 0" 0 scripts/setup
printf 'INSTALL_CMD="exit 7"\n' >> project.config
expect "setup: another INSTALL_CMD failure still fails setup (its exit code)" 7 scripts/setup
mv uv.lock "$work/uv.lock.bak"
expect "setup: a failing INSTALL_CMD without the lockfile is skipped, not run" 0 scripts/setup
mv "$work/uv.lock.bak" uv.lock
git checkout -q check.config src pyproject.toml project.config scripts
)


echo "== node project: licences (needs npm)"
if command -v npm >/dev/null 2>&1; then
gen node node
(
cd node || exit 1
printf '{"name":"t","version":"0.1.0","private":true,"type":"module","scripts":{"build":"tsc --noEmit"}}\n' > package.json
mkdir -p src; printf 'export function add(a: number, b: number): number {\n  return a + b;\n}\n' > src/calc.ts
printf 'import { expect, test } from "vitest";\nimport { add } from "./calc";\n\ntest("add", () => {\n  expect(add(1, 2)).toBe(3);\n});\n' > src/calc.test.ts
printf '{"compilerOptions":{"strict":true,"noEmit":true,"target":"es2022","module":"esnext","moduleResolution":"bundler","skipLibCheck":true},"include":["src"]}\n' > tsconfig.json
printf 'import tseslint from "typescript-eslint";\n\nexport default tseslint.config(...tseslint.configs.recommended);\n' > eslint.config.mjs
echo 20 > .nvmrc
npm install -D prettier eslint typescript-eslint typescript vitest @vitest/coverage-v8 >/dev/null 2>&1
npx prettier --write src package.json tsconfig.json eslint.config.mjs >/dev/null
commit_all .
expect "node: scripts/check all passes (also with coverage/ and node_modules/ present)" 0 scripts/check all
expect "node: licenses pass on MIT/Apache dependencies" 0 scripts/check licenses
pk="$work/gplpkg"; mkdir -p "$pk"; echo '{"name":"gpl-local","version":"1.0.0","license":"GPL-3.0-only","main":"i.js"}' > "$pk/package.json"; echo "module.exports=1" > "$pk/i.js"
(cd "$pk" && npm pack >/dev/null 2>&1)
npm install --save "$pk/gpl-local-1.0.0.tgz" >/dev/null 2>&1
expect "node: a GPL-3.0 production dependency fails licenses" 1 scripts/check licenses
printf 'vulnerabilities: []\nmisconfigurations: []\nlicenses:\n  - id: GPL-3.0-only\n    paths: [package-lock.json]\n    statement: "separate tool, reviewed"\n    expired_at: 2099-01-01\n' > .trivyignore.yaml
expect "node: ... passes with a licence exception" 0 scripts/check licenses
sed -i 's/2099-01-01/2026-01-01/' .trivyignore.yaml
expect "node: ... fails again when the exception expired" 1 scripts/check licenses
)
else echo "skip node tests (no npm)"; fi

echo "== project.config, markers, update-standard preconditions, standard-version"
(
cd none || exit 1
expect "project.config exists and is a guardrail file" 0 bash -c "test -f project.config && grep -qF '^project\\.config\$' .guardrails"
expect "project.config is in CODEOWNERS and the sandbox denyWrite list" 0 bash -c "grep -q '^/project.config' CODEOWNERS && jq -e '.sandbox.filesystem.denyWrite | index(\"./project.config\")' .claude/settings.json"
expect "check.config holds no project values" 1 grep -qE '^(COVERAGE_TOTAL_MIN|VALE_EXCLUDE|ARCH_CMD)=' check.config
expect "project.config holds the coverage thresholds, VALE_EXCLUDE and the playbook variables" 0 bash -c "grep -q '^COVERAGE_TOTAL_MIN=' project.config && grep -q '^VALE_EXCLUDE=' project.config && grep -q '^ARCH_CMD=' project.config"
expect "markers: every shared file has a project marker" 0 bash -c "grep -q 'project rules: below this line' AGENTS.md && grep -q 'project rules: below this line' CLAUDE.md && grep -q 'project principles: below this line' CONSTITUTION.md && for f in .guardrails lefthook.yml .gitignore CODEOWNERS; do grep -q '^# project: below this line' \$f || exit 1; done"
expect "project.config overrides check.config in scripts/check" 0 bash -c "printf 'LINT_CMD=\"echo from-project-config\"\n' >> project.config && out=\$(scripts/check fast 2>&1); git checkout -q project.config; grep -q from-project-config <<<\"\$out\""
printf 'FORMAT_FILE_CMD="touch {file}.fmt"\n' >> project.config
echo x > fmt-probe.txt
hookf() { echo "{\"tool_input\":{\"file_path\":\"$PWD/fmt-probe.txt\"}}" | CLAUDE_PROJECT_DIR=$PWD bash .claude/hooks/format-file.sh; }
expect "format-file hook reads FORMAT_FILE_CMD from project.config" 0 bash -c "$(declare -f hookf); hookf; test -f fmt-probe.txt.fmt"
rm -f fmt-probe.txt fmt-probe.txt.fmt; git checkout -q project.config
printf '2\tdev\tbash\tgit status\n' >> tests/hooks/project-cases.tsv
expect "hooks: a wrong project case fails scripts/check hooks" 1 scripts/check hooks
git checkout -q tests/hooks/project-cases.tsv
printf '2\tchore/TST-9-update-dev-standard\tbash\tgit commit -m "chore(TST-9): update dev-standard to v1.0.0"\n2\tchore/TST-9-other\tbash\tgit commit -m "docs: x"\n' >> tests/hooks/project-cases.tsv
expect_out "hooks: update_level ai-assist (default): the update branch is not an agent branch" "PASS hooks" scripts/check hooks
git checkout -q tests/hooks/project-cases.tsv
cp "$work/agent/tests/hooks/project-cases.tsv" "$work/agent-cases.bak"
printf '0\tchore/TST-9-update-dev-standard\tbash\tgit commit -m "chore(TST-9): update dev-standard to v1.0.0"\n2\tchore/TST-9-other\tbash\tgit commit -m "docs: x"\n' >> "$work/agent/tests/hooks/project-cases.tsv"
expect_out "hooks: update_level agentic: the update branch is an agent branch, another chore branch is not" "PASS hooks" bash -c "cd '$work/agent' && scripts/check hooks"
cp "$work/agent-cases.bak" "$work/agent/tests/hooks/project-cases.tsv"
git checkout -q tests/hooks/project-cases.tsv
echo "-- update-standard preconditions"
expect "update-standard: no issue -> exit 2" 2 scripts/update-standard
expect "update-standard: a wrong key -> exit 2" 2 scripts/update-standard APP-1
cp -r . "$work/none-rel" 2>/dev/null
( cd "$work/none-rel" && sed -i 's|^_src_path: .*|_src_path: ./dev-standard|' .copier-answers.yml
  expect_out "update-standard: a relative _src_path is named" "is './dev-standard', a relative path" scripts/update-standard TST-1
  expect_out "update-standard: ... and the fix is given" "set _src_path in .copier-answers.yml to gh:<owner>/dev-standard" scripts/update-standard TST-1
  expect "update-standard: ... exit 2" 2 scripts/update-standard TST-1 )
rm -rf "$work/none-rel"
expect_out "standard-version: reads the source and says so (never fails)" "standard|standard-version" scripts/check standard-version
expect "standard-version: exit 0" 0 scripts/check standard-version
)

echo "== release rules of tests/update-tests.sh: a release without upgrade notes fails"
rr="$work/rr"; rm -rf "$rr"; cp -a "$here" "$rr" 2>/dev/null
RR() { (cd "$rr" && RELEASE_RULES_ONLY=1 TAG_MAP="v0.1.0=ce35080 v0.2.0=db58a20" tests/update-tests.sh "$work/rr-work"); }
if git -C "$here" rev-parse -q --verify ce35080 >/dev/null && git -C "$here" rev-parse -q --verify db58a20 >/dev/null; then
    expect "release rules: the real CHANGELOG passes" 0 RR
    python3 - "$rr/CHANGELOG.md" <<'PY'
import re, sys
p = sys.argv[1]
s = open(p).read()
s = re.sub(r"### Upgrade notes\n.*?(?=\n## v0\.2\.0)", "### Upgrade notes\n\n", s, count=1, flags=re.S)
open(p, "w").write(s)
PY
    expect "release rules: empty Upgrade notes fail" 1 RR
    (cd "$here" && git show HEAD:CHANGELOG.md > /dev/null 2>&1); cp "$here/CHANGELOG.md" "$rr/CHANGELOG.md"
    git -C "$rr" mv template/scripts/sync-constitution template/scripts/sync-constitution-renamed 2>/dev/null || mv "$rr/template/scripts/sync-constitution" "$rr/template/scripts/sync-constitution-renamed"
    expect "release rules: a renamed standard file that the notes do not name fails" 1 RR
else echo "skip release-rule tests (history without the v0.1.0 and v0.2.0 commits)"; fi
rm -rf "$rr" "$work/rr-work"

echo "== hooks cases (jq, python3 and sed parsers)"
(cd py && expect_out "hooks: all parsers" "PASS hooks \([0-9]+ cases x 3 parsers: sed python jq\)" scripts/check hooks)

echo "== line endings: a checkout with core.autocrlf=true (the Git for Windows default) keeps LF (issue 28)"
# git ls-files --eol prints w/lf or w/crlf for the working tree (grep on Windows hides a CR).
weol() { git -C "$1" ls-files --eol -- "$2" | awk '{print $2}'; }
rm -rf eol-attr eol-noattr none-noattr
expect "eol: a new project has .gitattributes with eol=lf" 0 grep -qx '\* text=auto eol=lf' none/.gitattributes
G -c core.autocrlf=true clone -q "$work/none" eol-attr
for f in scripts/check tests/hooks/cases.tsv check.config .claude/hooks/git-policy.sh; do
    expect "eol: autocrlf=true clone: $f is LF" 0 test "$(weol eol-attr "$f")" = w/lf
done
expect_out "eol: autocrlf=true clone: scripts/check hooks passes with every parser" "PASS hooks \([0-9]+ cases x 3 parsers" bash -c 'cd eol-attr && scripts/check hooks'
# The failing case: without .gitattributes the same clone has CRLF files.
cp -r none none-noattr
(cd none-noattr && git rm -q .gitattributes && G commit -q --no-verify -m "chore: no attributes")
G -c core.autocrlf=true clone -q "$work/none-noattr" eol-noattr
expect "eol: autocrlf=true clone without .gitattributes: tests/hooks/cases.tsv is CRLF" 0 test "$(weol eol-noattr tests/hooks/cases.tsv)" = w/crlf
# A case file that an editor saved with CRLF: the CR is not part of the command (python's json
# rejects a raw CR, so without the strip the correct case reads as allowed and fails).
(
cd eol-attr || exit 1
printf '2\tclaude/x\tbash\tgit tag v9\r\n' > tests/hooks/project-cases.tsv
expect_out "eol: a CRLF project case passes with every parser" "PASS hooks \([0-9]+ cases x 3 parsers" scripts/check hooks
printf '0\tclaude/x\tbash\tgit tag v9\r\n' > tests/hooks/project-cases.tsv
expect "eol: a wrong CRLF project case fails" 1 scripts/check hooks
rm -f tests/hooks/project-cases.tsv
)
# jq.exe on Windows ends every output line with CRLF ($crjq: the stub from the repo-settings section).
expect_out "eol: a jq that writes CRLF: scripts/check hooks passes with the jq parser" "PASS hooks \([0-9]+ cases x [0-9] parsers: [a-z ]*jq" env PATH="$crjq:$PATH" bash -c 'cd none && scripts/check hooks'
# The python parser writes no CR before its newline (Windows text mode adds one unless told not to).
expect "eol: the python parser prints a path without CR" 0 bash -c 'source none/.claude/hooks/parse-input.sh; input="{\"tool_input\":{\"file_path\":\"/p/README.md\"}}"; [[ "$(HOOK_PARSER=python hook_paths | od -An -c | tr -d " \n")" == "/p/README.md\\n" ]]'
rm -rf eol-attr eol-noattr none-noattr

echo "== hooks cases render per AI level: all 16 combinations of the four levels"
for fl in ai-assist agentic; do for bl in ai-assist agentic; do for rl in ai-assist agentic; do for ul in ai-assist agentic; do
    d="lv-$fl-$bl-$rl-$ul"
    uvx --from copier==9.7.1 copier copy --trust --defaults --skip-tasks --vcs-ref HEAD "$here" "$d" \
        --data project_name=T --data issue_key=TST --data stack=none --data platform=github \
        --data feature_level="$fl" --data bug_level="$bl" --data release_level="$rl" --data update_level="$ul" >/dev/null 2>&1
    commit_all "$d" >/dev/null 2>&1
    (cd "$d" && expect_out "levels $fl/$bl/$rl/$ul: scripts/check hooks passes" "PASS hooks" scripts/check hooks)
done; done; done; done
# the failing case: a row that assumes the other level is red
(cd lv-agentic-agentic-agentic-agentic && printf '2\tdev\tbash\tgit switch -c feat/APP-9-x\n' >> tests/hooks/project-cases.tsv \
    && expect "levels: a case that assumes ai-assist fails on an agentic project" 1 scripts/check hooks)

echo "== verify-package (network)"
v="$here/template/scripts/verify-package"
expect "verify-package: pypi requests exists" 0 "$v" pypi requests
expect "verify-package: pypi unknown package -> exit 1" 1 "$v" pypi dev-standard-no-such-package-zz
expect "verify-package: npm left-pad 1.3.0" 0 "$v" npm left-pad 1.3.0
expect "verify-package: npm missing version -> exit 1" 1 "$v" npm left-pad 99.0.0
expect "verify-package: crates serde" 0 "$v" crates serde
expect "verify-package: nuget Newtonsoft.Json" 0 "$v" nuget Newtonsoft.Json
expect "verify-package: pub http" 0 "$v" pub http
expect "verify-package: usage error -> exit 2" 2 "$v" cobol x

pass="$(grep -c '^ok ' "$res")"; failn="$(grep -c '^FAIL ' "$res")"
echo; echo "passed: $pass  failed: $failn  (work dir: $work)"
[[ $failn -eq 0 ]]

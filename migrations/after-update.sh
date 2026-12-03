#!/usr/bin/env bash
#
# Copier migration of dev-standard for every update (stage "after", run in the project directory
# by `copier update` after the merge):
#   after-update.sh <os>      (<os>: the value of {{ _copier_conf.os }}: linux, macos or windows)
# 1. stops on Windows when this bash is not the bash of Git for Windows (for example WSL);
# 2. sets the executable bit of the scripts and hooks;
# 3. runs scripts/post-update (constitution copy, vendored rule sets).
# Copier runs a migration string through cmd.exe on Windows, and cmd.exe reads `;`, `&&` and
# `2>/dev/null` itself: the steps live in this script, and copier.yml calls it with
# `bash "<path>" <os>`. The script reads no path from $0 (backslashes on Windows).
set -u
os="${1:?usage: after-update.sh <os>}"

if [[ "$os" == windows ]]; then
    case "$(uname -s)" in
        MINGW* | MSYS*) ;;
        *)
            echo "dev-standard on Windows runs in Git Bash: cmd.exe started a bash on $(uname -s) (WSL, for example)." >&2
            echo "Run Copier from Git Bash, so that 'bash' on PATH is the bash of Git for Windows." >&2
            exit 1
            ;;
    esac
fi

chmod +x scripts/* .claude/hooks/*.sh 2>/dev/null
[[ -f scripts/post-update ]] && bash scripts/post-update

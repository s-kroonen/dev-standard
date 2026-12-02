#!/usr/bin/env bash
#
# Copier task of dev-standard, run by `copier copy` in the new project directory:
#   after-copy.sh <os>        (<os>: the value of {{ _copier_conf.os }}: linux, macos or windows)
# 1. stops on Windows when this bash is not the bash of Git for Windows (for example WSL);
# 2. creates the git repository with the branch `dev`, unless the directory has one;
# 3. replaces __TODAY__ in the rendered files with the date of the copy.
# Copier runs a task string through cmd.exe on Windows, and cmd.exe reads `|`, `||` and `$(...)`
# itself: the shell steps live in this script, and copier.yml calls it with `bash "<path>" <os>`.
# Copier renders the template path on Windows with backslashes, so the script reads no path
# from $0.
set -eu
os="${1:?usage: after-copy.sh <os>}"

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

[[ -d .git ]] || git init -q -b dev
grep -rl __TODAY__ . --exclude-dir=.git | xargs -r sed -i "s/__TODAY__/$(date +%F)/g"

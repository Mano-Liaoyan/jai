#!/usr/bin/env bash
# Create a new, self-contained Jai project from template/ and add it to the
# VS Code workspace.
#
#   ./new-project.sh <name>      -> projects/<name>/, builds bin/<name>.exe
set -euo pipefail

name="${1:-}"
root="$(cd "$(dirname "$0")" && pwd)"
dest="$root/projects/$name"
workspace="$root/jai.code-workspace"

if [[ ! "$name" =~ ^[A-Za-z_][A-Za-z0-9_-]*$ ]]; then
    echo "usage: $0 <name>   (letters, digits, _ and -; must not start with a digit)" >&2
    exit 1
fi
if [[ -e "$dest" ]]; then
    echo "error: projects/$name already exists" >&2
    exit 1
fi

cp -r "$root/template" "$dest"
sed -i "s|\"folders\": \[|&\n        { \"path\": \"projects/$name\" },|" "$workspace"

echo "Created projects/$name"
echo "  build:  jai projects/$name/build.jai - -run"
echo "  VS Code: reload the window if jai.code-workspace is already open"

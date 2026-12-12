#!/usr/bin/env bash
# Give one session (or one task) its own checkout, so sessions sharing a machine never switch
# branches or reuse build output under each other.
#
#   scripts/worktree.sh <branch> [<start-point>]
#
# Creates ../worktrees/<name>/sevo next to this checkout, on <branch>. The folder itself must be
# named "sevo": Tools/OpEval and Apps/OpMac depend on the root package by path under that name,
# and SwiftPM names a path package after its folder. ../worktrees/<name>/models links to the
# shared ../models, so op-eval and the smoke tools still find the models.
# A new branch starts from <start-point> (default origin/main); an existing local or remote
# branch is checked out as it is. Prints the worktree path.
# Each worktree has its own .build, Tools/OpEval/.build-xcode and work/ folders.
#
#   scripts/worktree.sh --list            # all worktrees
#   scripts/worktree.sh --remove <branch> # remove a clean worktree (never forces)
set -euo pipefail

repo="$(git rev-parse --show-toplevel)"
cd "$repo"
parent="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")"
parent="$(dirname "$parent")"

name_for() { printf '%s' "$1" | tr '/' '-' | tr -cd 'A-Za-z0-9._-'; }
path_for() { printf '%s/worktrees/%s/sevo' "$parent" "$(name_for "$1")"; }

case "${1:-}" in
  ""|-h|--help) sed -n '2,16p' "$0"; exit 0 ;;
  --list) git worktree list; exit 0 ;;
  --remove)
    [ -n "${2:-}" ] || { echo "usage: $0 --remove <branch>" >&2; exit 2; }
    p="$(path_for "$2")"
    git worktree remove "$p"
    rm -f "$(dirname "$p")/models"
    rmdir "$(dirname "$p")" 2>/dev/null || true
    exit 0 ;;
esac

branch="$1"
start="${2:-origin/main}"
path="$(path_for "$branch")"

if [ -e "$path" ]; then
  echo "$path already exists" >&2
  echo "$path"
  exit 0
fi

mkdir -p "$(dirname "$path")"
if [ -d "$parent/models" ] && [ ! -e "$(dirname "$path")/models" ]; then
  ln -s "$parent/models" "$(dirname "$path")/models"
fi
git fetch --quiet origin
if git show-ref --verify --quiet "refs/heads/$branch"; then
  git worktree add "$path" "$branch" >&2
elif git show-ref --verify --quiet "refs/remotes/origin/$branch"; then
  git worktree add --track -b "$branch" "$path" "origin/$branch" >&2
else
  git worktree add --no-track -b "$branch" "$path" "$start" >&2
fi
echo "$path"

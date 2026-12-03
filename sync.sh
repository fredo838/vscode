#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"

UPSTREAM_REMOTE="upstream"
UPSTREAM_URL="https://github.com/microsoft/vscode.git"
MAIN_BRANCH="main"

if [[ -n "$(git status --porcelain)" ]]; then
	echo "error: working tree is not clean. Commit or stash your changes first." >&2
	git status --short
	exit 1
fi

ORIGINAL_BRANCH="$(git symbolic-ref --quiet --short HEAD || true)"
if [[ -z "$ORIGINAL_BRANCH" ]]; then
	echo "error: HEAD is detached. Check out a branch first." >&2
	exit 1
fi

if ! git remote get-url "$UPSTREAM_REMOTE" >/dev/null 2>&1; then
	echo "Adding remote '$UPSTREAM_REMOTE' -> $UPSTREAM_URL"
	git remote add "$UPSTREAM_REMOTE" "$UPSTREAM_URL"
fi

echo "Fetching $UPSTREAM_REMOTE/$MAIN_BRANCH and origin..."
git fetch "$UPSTREAM_REMOTE" "$MAIN_BRANCH"
git fetch origin

# Refuse to rewrite the branch if origin has commits this clone lacks (e.g. pushed from
# another machine): rebasing and force-pushing would silently drop them.
if [[ "$ORIGINAL_BRANCH" != "$MAIN_BRANCH" ]] && git rev-parse --verify --quiet "origin/$ORIGINAL_BRANCH" >/dev/null \
	&& ! git merge-base --is-ancestor "origin/$ORIGINAL_BRANCH" "$ORIGINAL_BRANCH"; then
	echo "error: origin/$ORIGINAL_BRANCH has commits that local '$ORIGINAL_BRANCH' does not." >&2
	echo "Bring them in first (e.g. 'git rebase origin/$ORIGINAL_BRANCH'), then re-run." >&2
	exit 1
fi

echo "Syncing local '$MAIN_BRANCH' with $UPSTREAM_REMOTE/$MAIN_BRANCH..."
# Local main mirrors upstream: refuse to publish commits of its own (ahead or diverged).
if ! git merge-base --is-ancestor "$MAIN_BRANCH" "$UPSTREAM_REMOTE/$MAIN_BRANCH"; then
	echo "error: local '$MAIN_BRANCH' has commits that $UPSTREAM_REMOTE/$MAIN_BRANCH does not; not syncing it." >&2
	echo "Move them to a branch, then reset '$MAIN_BRANCH' to $UPSTREAM_REMOTE/$MAIN_BRANCH." >&2
	exit 1
fi
git checkout "$MAIN_BRANCH"
git merge --ff-only "$UPSTREAM_REMOTE/$MAIN_BRANCH"

echo "Pushing '$MAIN_BRANCH' to origin..."
if ! git push origin "$MAIN_BRANCH"; then
	echo "error: pushing '$MAIN_BRANCH' to origin failed." >&2
	git checkout "$ORIGINAL_BRANCH"
	exit 1
fi

if [[ "$ORIGINAL_BRANCH" != "$MAIN_BRANCH" ]]; then
	echo "Rebasing '$ORIGINAL_BRANCH' onto '$MAIN_BRANCH'..."
	git checkout "$ORIGINAL_BRANCH"
	if ! git rebase "$MAIN_BRANCH"; then
		echo "error: rebase of '$ORIGINAL_BRANCH' onto '$MAIN_BRANCH' hit conflicts." >&2
		echo "Resolve them, then run 'git rebase --continue' (or 'git rebase --abort')," >&2
		echo "then push with 'git push --force-with-lease --force-if-includes origin $ORIGINAL_BRANCH'" >&2
		echo "and re-run the build step yourself: ./install.sh" >&2
		exit 1
	fi

	echo "Pushing rebased '$ORIGINAL_BRANCH' to origin..."
	git push --force-with-lease --force-if-includes origin "$ORIGINAL_BRANCH"
fi

echo "Installing dependencies and compiling..."
bash ./install.sh

echo "Done. Synced '$MAIN_BRANCH' with $UPSTREAM_REMOTE/$MAIN_BRANCH, pushed to origin,"
echo "rebased '$ORIGINAL_BRANCH' onto it, and rebuilt."
echo "Compiled output is in ./out (launch with ./scripts/code.sh)."

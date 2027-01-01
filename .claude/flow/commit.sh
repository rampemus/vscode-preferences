#!/usr/bin/env bash
# Commits the staged changes with a single-line message of 5-8 words,
# written by claude, saying why. Runs claude on the host; this repo has no devcontainer.
# Makes no commit if nothing is staged.
#
# Usage: commit.sh [--host]
# --host is accepted and ignored, so the same command works as in atmos.
set -euo pipefail

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
log() { printf '==> %s\n' "$1" >&2; }

[ "${1:-}" = --host ] && shift
[ $# -eq 0 ] || die "usage: commit.sh [--host]"
command -v claude >/dev/null 2>&1 || die "'claude' is required but not on PATH"

root=$(git -C "$PWD" rev-parse --show-toplevel 2>/dev/null) \
  || die "not inside a git repository: $PWD"

if git -C "$root" diff --cached --quiet; then
  echo "commit.sh: nothing staged — git add the changes to commit first"
  exit 0
fi

diff=$(git -C "$root" diff --cached)
history=$(git -C "$root" log --format=%s -10 2>/dev/null || true)

# Quoted heredoc plus placeholder substitution: the diff may contain any
# character bash would otherwise try to parse.
IFS= read -r -d '' prompt <<'PROMPT' || true
Below is a staged git diff from a repository at @@ROOT@@. Write a
single-line git commit message of 5 to 8 words that says why these changes
were made, not a restatement of what changed. Imperative mood, no trailing
period. Match the tone of the recent commit subjects below, but not their
length. Reply with only the commit
message text, nothing else: no quotes, no markdown, no explanation.

Recent commit subjects:
@@HISTORY@@

Diff:
@@DIFF@@
PROMPT
prompt=${prompt//@@ROOT@@/$root}
prompt=${prompt//@@HISTORY@@/$history}
prompt=${prompt//@@DIFF@@/$diff}

log "asking claude for a commit message"
# Message only, no file access needed, so no permission bypass
message=$(cd "$root" && claude -p "$prompt" --model haiku --output-format text | head -n1)
[ -n "$message" ] || die "commit.sh: claude returned no commit message"
words=$(wc -w <<<"$message" | tr -d ' ')
# Prompt asks for 5-8 but allow 3-10, since claude often misses the range
(( words >= 3 && words <= 10 )) \
  || die "commit.sh: message has $words words, want 3-10: $message"

log "committing: $message"
git -C "$root" commit -m "$message"

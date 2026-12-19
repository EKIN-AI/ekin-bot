#!/usr/bin/env bash
# Purpose: record one local Claude review run (/code-review + /security-review)
# as a GitHub Task issue for the pushed head commit. Each run is its own task,
# labelled `claude-review`, naming the reviewed SHA, the PR and the findings;
# a passing review closes it as completed, a failing one stays open. Older open
# review tasks for the same branch are closed as superseded. The CI review gate
# passes only when a completed task exists for the PR's current head SHA, so any
# later push needs a new review.
# Usage: scripts/ci/claude-review-status.sh <pass|fail> <summary.md>
set -euo pipefail
result="${1:?pass or fail}"; summary="${2:?path to the review summary (markdown)}"
case "$result" in pass|fail) ;; *) echo "result must be pass or fail" >&2; exit 2;; esac
[ -s "$summary" ] || { echo "summary file is empty" >&2; exit 2; }

sha="$(git rev-parse HEAD)"; branch="$(git branch --show-current)"
[ -z "$(git status --porcelain --untracked-files=no)" ] || { echo "uncommitted changes: commit, review and push first" >&2; exit 1; }
git fetch -q origin "$branch"
[ "$(git rev-parse FETCH_HEAD)" = "$sha" ] || { echo "HEAD $sha is not what origin/$branch holds: push first" >&2; exit 1; }

repo="$(gh repo view --json nameWithOwner -q .nameWithOwner)"
gh label create claude-review --repo "$repo" --color 5319e7 --description "One local Claude review run" >/dev/null 2>&1 || true
pr="$(gh pr view --json number -q .number 2>/dev/null || true)"

# Supersede earlier open review tasks for this branch.
gh issue list --repo "$repo" --label claude-review --state open --limit 100 --json number,body \
  -q ".[] | select(.body | contains(\"Branch: \`$branch\`\")) | .number" |
  while read -r n; do gh issue close "$n" --repo "$repo" --reason "not planned" --comment "Superseded by a newer review of \`$branch\`." >/dev/null; done

pr_line=""; [ -n "$pr" ] && pr_line="PR: #$pr"$'\n'
body="$(printf 'Reviewed commit: `%s`\nBranch: `%s`\n%sResult: **%s**\n\n%s\n' \
  "$sha" "$branch" "$pr_line" "$result" "$(cat "$summary")")"
url="$(gh issue create --repo "$repo" --label claude-review \
  --title "Claude review: $branch @ ${sha:0:7} ($result)" --body "$body")"
num="${url##*/}"
if [ "$result" = pass ]; then
  gh issue close "$num" --repo "$repo" --reason completed >/dev/null
else
  gh issue edit "$num" --repo "$repo" --add-assignee @me >/dev/null || true
fi

# Re-run the CI gate for this commit so it picks up the new task. The gate may
# still be queued from the push, so wait for it (up to ~2 minutes) first.
for _ in $(seq 1 24); do
  run="$(gh run list --repo "$repo" --workflow review-gate.yml --commit "$sha" --limit 1 --json databaseId,status \
    -q '.[0] | select(.status == "completed") | .databaseId' 2>/dev/null || true)"
  [ -n "$run" ] && { gh run rerun "$run" --repo "$repo" >/dev/null 2>&1 || true; break; }
  sleep 5
done
[ -z "${run:-}" ] && echo "Gate run for $sha not finished yet; it will pick up the task on its next run (or re-run it)."
echo "Review task $url ($result) for $sha${pr:+, PR #$pr}"

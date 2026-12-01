#!/usr/bin/env bash
# Publishes this job's results to the results branch, under <commit>/<job id>/.
#
# Several jobs of the same run finish close together and all push to the same branch, so a
# push can be rejected because the branch moved. Each attempt therefore starts from the
# current tip and re-applies this job's own directory; jobs never touch each other's
# directories, so there is nothing to merge.
#
# Environment:
#   GH_TOKEN            token with contents:write (only needed for an https remote)
#   GITHUB_REPOSITORY   owner/name (set by Actions)
#   GITHUB_SHA          commit the job ran for (set by Actions)
#   ZC_JOB              job id, becomes the directory name
#   ZC_RESULTS_REMOTE   override the remote (used by the local test)
#   ZC_RESULTS_BRANCH   default ci-results
#   ZC_KEEP_COMMITS     how many commits' worth of results to keep (default 20)
#   ZC_KEEP_PICTURES    for how many of the newest commits the pictures of the window are kept (default 5)

# shellcheck source=ci/lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

finish_result || log "could not write result.json"

branch="${ZC_RESULTS_BRANCH:-ci-results}"
commit="${GITHUB_SHA:-local}"
keep="${ZC_KEEP_COMMITS:-20}"
keep_pictures="${ZC_KEEP_PICTURES:-5}"
remote="${ZC_RESULTS_REMOTE:-https://github.com/${GITHUB_REPOSITORY:-}.git}"

# Keep the branch small: shrink screenshots, cap log length, drop anything large. Pictures of
# the app's own window and of its icon stay as they were drawn: they are small, and they are
# there to be looked at pixel by pixel.
if command -v sips >/dev/null 2>&1; then
  find "$ZC_RESULTS/shots" -name '*.png' -not -path '*/shots/win/*' -not -path '*/shots/icon/*' \
    -exec sips -Z 1400 {} \; >/dev/null 2>&1 || true
fi
find "$ZC_RESULTS/logs" -type f -name '*.txt' | while IFS= read -r file; do
  if [ "$(wc -l <"$file")" -gt 3000 ]; then
    tail -n 3000 "$file" >"$file.cut" && mv "$file.cut" "$file"
  fi
done
find "$ZC_RESULTS" -type f -size +3M -exec rm -f {} \;
rm -f "$ZC_RESULTS/steps.jsonl" "$ZC_RESULTS/experiments.jsonl" "$ZC_RESULTS/host.json"

auth=()
case "$remote" in
  https://*)
    if [ -z "${GH_TOKEN:-}" ]; then
      log "no GH_TOKEN: results are not published"
      exit 0
    fi
    # The token goes into a request header, not into the remote URL, so it cannot end up in git's output.
    basic=$(printf 'x-access-token:%s' "$GH_TOKEN" | base64 | tr -d '\n')
    auth=(-c "http.extraheader=AUTHORIZATION: basic $basic")
    ;;
esac

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

attempt=0
while [ "$attempt" -lt 6 ]; do
  attempt=$((attempt + 1))
  rm -rf "$work/repo"
  git init -q "$work/repo"
  (
    cd "$work/repo" || exit 1
    git remote add origin "$remote"
    if git ${auth[@]+"${auth[@]}"} fetch -q --depth 1 origin "$branch" 2>/dev/null; then
      git checkout -q -B "$branch" FETCH_HEAD
    else
      git checkout -q --orphan "$branch"
    fi

    rm -rf "${commit:?}/${ZC_JOB:?}"
    mkdir -p "$commit"
    cp -R "$ZC_RESULTS" "$commit/$ZC_JOB"

    # INDEX lists the commits that have results, oldest first; older ones are pruned.
    touch INDEX
    grep -qx "$commit" INDEX || printf '%s\n' "$commit" >>INDEX
    total="$(wc -l <INDEX | tr -d ' ')"
    if [ "$total" -gt "$keep" ]; then
      head -n "$((total - keep))" INDEX | while IFS= read -r old; do
        [ -n "$old" ] && rm -rf "./$old"
      done
      tail -n "$keep" INDEX >INDEX.new && mv INDEX.new INDEX
    fi
    # The pictures of the window are most of what a run adds (measured: 23 of 42 MB over three
    # systems), and they are looked at for the newest commits. Older commits keep the rest.
    total="$(wc -l <INDEX | tr -d ' ')"
    if [ "$total" -gt "$keep_pictures" ]; then
      head -n "$((total - keep_pictures))" INDEX | while IFS= read -r old; do
        [ -n "$old" ] && rm -rf "./$old"/*/shots/win
      done
    fi

    git add -A
    git -c user.name="zonecloak-ci" -c user.email="zonecloak-ci@users.noreply.github.com" \
      commit -q -m "results: ${commit:0:12} $ZC_JOB" || exit 0
    git ${auth[@]+"${auth[@]}"} push -q origin "HEAD:refs/heads/$branch"
  ) && { log "results published (attempt $attempt)"; exit 0; }
  sleep $((1 + RANDOM % 8))
done

log "results could not be published after $attempt attempts"
exit 1

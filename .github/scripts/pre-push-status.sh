#!/bin/sh
# Did `mix pre_push` pass on this pull request's head? (#4951)
#
# A pull request's CI runs no static checks (#2832): they run in `mix
# pre_push`, which records a `pre_push` commit status on HEAD when every step
# passes, described as `passed on <tree>` (mix.exs, pre_push_record_status/1).
# This reads the head's statuses and says what it finds, as a warning
# annotation when there is none, or when the one there names another tree
# (pre_push passed, then the content changed). It never fails: it always
# exits 0, which is what keeps the run's result as it was, since ci.yml lets
# no step fail quietly (no continue-on-error). Whether a missing status should
# fail the run is for a person to decide (#4945).
#
# Needs HEAD (the pull request's head commit), GITHUB_REPOSITORY and a
# GH_TOKEN that can read commit statuses; the head commit must be fetched, for
# its tree.

warn() {
  echo "::warning title=pre_push::$1"
  exit 0
}

[ -n "$HEAD" ] || warn "no head commit given: the pre_push status was not checked"

tree=$(git rev-parse "$HEAD^{tree}" 2>/dev/null) || tree=""

# The description of every successful pre_push status, newest first.
passed=$(gh api "repos/$GITHUB_REPOSITORY/commits/$HEAD/statuses" --paginate \
  --jq '.[] | select(.context == "pre_push" and .state == "success") | .description' 2>&1) ||
  warn "couldn't read the commit statuses of $HEAD: $(printf '%s' "$passed" | head -n 1)"

if [ -z "$passed" ]; then
  warn "no pre_push status on $HEAD: the static checks were not run here or there. Run mix pre_push before you push."
fi

if [ -n "$tree" ] && ! printf '%s\n' "$passed" | grep -q "$tree"; then
  warn "the pre_push status on $HEAD names another tree than its own ($tree): mix pre_push passed on other content. Run it again before you push."
fi

echo "mix pre_push passed on $HEAD${tree:+ (tree $tree)}"
exit 0

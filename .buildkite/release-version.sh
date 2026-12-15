#!/usr/bin/env bash
# Computes the release version and stores it in the release-version meta-data
# for the publish step.
#
# On the default branch it also records the version in package.json, commits it
# and tags the commit, then pushes both in one atomic push. It runs no dependency
# code: npm is only used with --ignore-scripts, and nothing is installed.
# GH_RELEASE_TOKEN (gh-authenticator, type releaser) is only needed there.

set -o nounset
set -o errexit
set -o pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

git fetch --tags --quiet origin
if [ "$(git rev-parse --is-shallow-repository)" = true ]; then
  git fetch --unshallow --quiet origin
fi

DEFAULT_BRANCH="${BUILDKITE_PIPELINE_DEFAULT_BRANCH:-$(git symbolic-ref --short refs/remotes/origin/HEAD | sed 's#^origin/##')}"
export RELEASE_BRANCH="$DEFAULT_BRANCH"

on_default_branch() {
  [ "$BUILDKITE_BRANCH" = "$DEFAULT_BRANCH" ]
}

# Prints 0 if $1 > $2, else 1 (numeric X.Y.Z only).
version_gt() {
  local a b i
  IFS=. read -r -a a <<<"${1%%[-+]*}"
  IFS=. read -r -a b <<<"${2%%[-+]*}"
  for i in 0 1 2; do
    if [ "${a[i]:-0}" -gt "${b[i]:-0}" ]; then return 0; fi
    if [ "${a[i]:-0}" -lt "${b[i]:-0}" ]; then return 1; fi
  done
  return 1
}

if on_default_branch; then
  git checkout --quiet "$BUILDKITE_BRANCH"
  git pull --quiet --ff-only origin "$BUILDKITE_BRANCH"
fi

set +o errexit
VERSION="$(bash "$SCRIPT_DIR/auto-version.sh")"
status=$?
set -o errexit

if [ "$status" -eq 3 ]; then
  VERSION="$(git describe --tags --abbrev=0 --match='v[0-9]*.[0-9]*.[0-9]*' --exclude='v*-*' --exclude='v*+*')"
  echo "Nothing new to release; the publish step re-checks ${VERSION}"
  buildkite-agent meta-data set release-version "$VERSION"
  exit 0
elif [ "$status" -ne 0 ]; then
  exit "$status"
fi

if ! on_default_branch; then
  echo "Preview version: ${VERSION}"
  buildkite-agent meta-data set release-version "$VERSION"
  exit 0
fi

: "${GH_RELEASE_TOKEN:?GH_RELEASE_TOKEN is not set}"

RECORDED="$(node -p 'require("./package.json").version')"
if ! version_gt "${VERSION#v}" "$RECORDED"; then
  if git rev-parse --quiet --verify "refs/tags/v${RECORDED}" >/dev/null; then
    IFS=. read -r major minor patch <<<"${RECORDED%%[-+]*}"
    VERSION="v${major}.${minor}.$((patch + 1))"
  else
    VERSION="v${RECORDED}"
  fi
  echo "package.json (${RECORDED}) is not behind the tags; releasing ${VERSION}"
fi
NPM_VERSION="${VERSION#v}"

echo "--- :git: Recording ${NPM_VERSION} in package.json and tagging ${VERSION}"
npm version --no-git-tag-version --allow-same-version --ignore-scripts "$NPM_VERSION" >/dev/null
git add package.json
if [ -f package-lock.json ]; then
  git add package-lock.json
fi
if ! git diff --cached --quiet; then
  export GIT_COMMITTER_NAME="$BUILDKITE_BUILD_CREATOR"
  export GIT_COMMITTER_EMAIL="$BUILDKITE_BUILD_CREATOR_EMAIL"
  git commit --quiet -m "${NPM_VERSION} [skip ci]" --author="$BUILDKITE_BUILD_CREATOR <$BUILDKITE_BUILD_CREATOR_EMAIL>"
fi
git tag "$VERSION"

push_url="https://x-access-token:${GH_RELEASE_TOKEN}@github.com/${BUILDKITE_REPO#*github.com[:/]}"
git push --quiet --atomic "$push_url" "HEAD:${BUILDKITE_BRANCH}" "refs/tags/${VERSION}"

buildkite-agent meta-data set release-version "$VERSION"

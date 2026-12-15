#!/usr/bin/env bash
# Publishes the package to GitHub Packages with a version from auto-version.sh.
# On the default branch it also writes that version to package.json, commits it
# and tags the commit, so package.json tracks the latest release.
#
# GITHUB_TOKEN (releaser-packages) and GH_RELEASE_TOKEN (releaser) come from the
# gh-authenticator plugin on the step.

set -o nounset
set -o errexit
set -o pipefail

: "${GITHUB_TOKEN:?GITHUB_TOKEN is not set}"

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

if on_default_branch; then
  git checkout --quiet "$BUILDKITE_BRANCH"
  git pull --quiet --ff-only origin "$BUILDKITE_BRANCH"
fi

if ! VERSION="$(bash "$SCRIPT_DIR/auto-version.sh" 2>&1)"; then
  case "$VERSION" in
    *"no commits since"*)
      echo "Nothing to release: ${VERSION}"
      exit 0
      ;;
  esac
  echo "$VERSION" >&2
  exit 1
fi
NPM_VERSION="${VERSION#v}"

if on_default_branch; then
  DIST_TAG="latest"
else
  DIST_TAG="$(printf '%s' "$BUILDKITE_BRANCH" | tr -c '0-9A-Za-z-' '-')"
fi

NPM_AUTH_CONFIG="$(mktemp)"
trap 'rm -f "$NPM_AUTH_CONFIG"' EXIT
chmod 600 "$NPM_AUTH_CONFIG"
printf '@safetyculture:registry=https://npm.pkg.github.com\n//npm.pkg.github.com/:_authToken=%s\n' "$GITHUB_TOKEN" >"$NPM_AUTH_CONFIG"
export NPM_CONFIG_USERCONFIG="$NPM_AUTH_CONFIG"

echo "--- :npm: Installing dependencies"
npm ci

PACKAGE_NAME="$(node -p 'require("./package.json").name')"
npm version --no-git-tag-version --allow-same-version "$NPM_VERSION"

if on_default_branch; then
  export GIT_COMMITTER_NAME="$BUILDKITE_BUILD_CREATOR"
  export GIT_COMMITTER_EMAIL="$BUILDKITE_BUILD_CREATOR_EMAIL"
  git add package.json
  if [ -f package-lock.json ]; then
    git add package-lock.json
  fi
  git commit --quiet -m "${NPM_VERSION} [skip ci]" --author="$BUILDKITE_BUILD_CREATOR <$BUILDKITE_BUILD_CREATOR_EMAIL>"
  git tag "$VERSION"
fi

echo "--- :npm: Publishing ${PACKAGE_NAME}@${NPM_VERSION} (dist-tag ${DIST_TAG})"
if npm view "${PACKAGE_NAME}@${NPM_VERSION}" version >/dev/null 2>&1; then
  echo "${PACKAGE_NAME}@${NPM_VERSION} already published; skipping"
else
  npm publish --tag "$DIST_TAG"
fi

if ! on_default_branch; then
  exit 0
fi

: "${GH_RELEASE_TOKEN:?GH_RELEASE_TOKEN is not set}"

echo "--- :git: Pushing ${NPM_VERSION} [skip ci] and tag ${VERSION}"
push_url="https://x-access-token:${GH_RELEASE_TOKEN}@github.com/${BUILDKITE_REPO#*github.com[:/]}"
git push --quiet "$push_url" "HEAD:${BUILDKITE_BRANCH}"
git push --quiet "$push_url" "$VERSION"

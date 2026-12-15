#!/usr/bin/env bash
# Publishes the version from the release-version meta-data to GitHub Packages.
# On the default branch it publishes the tagged release commit, so the package
# always matches its tag; elsewhere it publishes the build commit as a preview.
#
# GITHUB_TOKEN comes from the gh-authenticator plugin (type releaser-packages).

set -o nounset
set -o errexit
set -o pipefail

: "${GITHUB_TOKEN:?GITHUB_TOKEN is not set}"

VERSION="$(buildkite-agent meta-data get release-version)"
if [ -z "$VERSION" ]; then
  echo "Nothing to publish"
  exit 0
fi
NPM_VERSION="${VERSION#v}"
DEFAULT_BRANCH="${BUILDKITE_PIPELINE_DEFAULT_BRANCH:-$(git symbolic-ref --short refs/remotes/origin/HEAD | sed 's#^origin/##')}"

if [ "$BUILDKITE_BRANCH" = "$DEFAULT_BRANCH" ]; then
  git fetch --quiet origin "refs/tags/${VERSION}:refs/tags/${VERSION}"
  git checkout --quiet "refs/tags/${VERSION}"
  DIST_TAG="latest"
else
  DIST_TAG="preview-$(printf '%s' "$BUILDKITE_BRANCH" | tr -c '0-9A-Za-z-' '-')"
fi

NPM_AUTH_CONFIG="$(mktemp)"
trap 'rm -f "$NPM_AUTH_CONFIG"' EXIT
chmod 600 "$NPM_AUTH_CONFIG"
printf '@safetyculture:registry=https://npm.pkg.github.com\n//npm.pkg.github.com/:_authToken=%s\n' "$GITHUB_TOKEN" >"$NPM_AUTH_CONFIG"
export NPM_CONFIG_USERCONFIG="$NPM_AUTH_CONFIG"

echo "--- :npm: Installing dependencies"
npm ci

if [ "$BUILDKITE_BRANCH" != "$DEFAULT_BRANCH" ]; then
  npm version --no-git-tag-version --allow-same-version --ignore-scripts "$NPM_VERSION" >/dev/null
fi

PACKAGE_NAME="$(node -p 'require("./package.json").name')"
RECORDED="$(node -p 'require("./package.json").version')"
if [ "$RECORDED" != "$NPM_VERSION" ]; then
  echo "package.json has ${RECORDED}, expected ${NPM_VERSION}" >&2
  exit 1
fi

echo "--- :npm: Publishing ${PACKAGE_NAME}@${NPM_VERSION} (dist-tag ${DIST_TAG})"
if npm view "${PACKAGE_NAME}@${NPM_VERSION}" version >/dev/null 2>&1; then
  echo "${PACKAGE_NAME}@${NPM_VERSION} already published; skipping"
else
  npm publish --tag "$DIST_TAG"
fi

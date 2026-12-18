#!/usr/bin/env bash
# Builds the package for the version in the release-version meta-data and
# uploads it as the release.tgz artifact. On the default branch it packs the
# tagged release commit; elsewhere it packs the build commit as a preview.
#
# Dependency and lifecycle scripts run here, where GITHUB_TOKEN is only the
# read-only github-token secret. The publish step never runs them.

set -o nounset
set -o errexit
set -o pipefail

VERSION="$(buildkite-agent meta-data get release-version --default none)"
if [ "$VERSION" = "none" ]; then
  echo "Nothing to pack"
  exit 0
fi
NPM_VERSION="${VERSION#v}"
DEFAULT_BRANCH="${BUILDKITE_PIPELINE_DEFAULT_BRANCH:-$(git symbolic-ref --short refs/remotes/origin/HEAD | sed 's#^origin/##')}"

if [ "$BUILDKITE_BRANCH" = "$DEFAULT_BRANCH" ]; then
  git fetch --quiet origin "refs/tags/${VERSION}:refs/tags/${VERSION}"
  git checkout --quiet "refs/tags/${VERSION}"
fi

if [ -n "${GITHUB_TOKEN:-}" ]; then
  NPM_AUTH_CONFIG="$(mktemp)"
  trap 'rm -f "$NPM_AUTH_CONFIG"' EXIT
  chmod 600 "$NPM_AUTH_CONFIG"
  printf '@safetyculture:registry=https://npm.pkg.github.com\n//npm.pkg.github.com/:_authToken=%s\n' "$GITHUB_TOKEN" >"$NPM_AUTH_CONFIG"
  export NPM_CONFIG_USERCONFIG="$NPM_AUTH_CONFIG"
fi

echo "--- :npm: Installing dependencies"
npm ci

if [ "$BUILDKITE_BRANCH" != "$DEFAULT_BRANCH" ]; then
  npm version --no-git-tag-version --allow-same-version --ignore-scripts "$NPM_VERSION" >/dev/null
fi
RECORDED="$(node -p 'require("./package.json").version')"
if [ "$RECORDED" != "$NPM_VERSION" ]; then
  echo "package.json has ${RECORDED}, expected ${NPM_VERSION}" >&2
  exit 1
fi

echo "--- :package: Packing ${NPM_VERSION}"
npm run --if-present prepublishOnly
TARBALL="$(npm pack --silent | tail -n 1)"
mv "$TARBALL" release.tgz
buildkite-agent artifact upload release.tgz

#!/usr/bin/env bash
# Publishes the release.tgz artifact built by the pack step to GitHub Packages.
# It runs no package or dependency scripts (--ignore-scripts), so the publish
# token never reaches them, and it never moves the latest dist-tag backwards.
#
# GITHUB_TOKEN comes from the gh-authenticator plugin (type releaser-packages).

set -o nounset
set -o errexit
set -o pipefail

: "${GITHUB_TOKEN:?GITHUB_TOKEN is not set}"

VERSION="$(buildkite-agent meta-data get release-version --default none)"
if [ "$VERSION" = "none" ]; then
  echo "Nothing to publish"
  exit 0
fi
NPM_VERSION="${VERSION#v}"
DEFAULT_BRANCH="${BUILDKITE_PIPELINE_DEFAULT_BRANCH:-$(git symbolic-ref --short refs/remotes/origin/HEAD | sed 's#^origin/##')}"

buildkite-agent artifact download release.tgz .
PACKAGE_JSON="$(tar -xzOf release.tgz package/package.json)"
PACKAGE_NAME="$(printf '%s' "$PACKAGE_JSON" | node -p 'JSON.parse(require("fs").readFileSync(0, "utf8")).name')"
PACKED="$(printf '%s' "$PACKAGE_JSON" | node -p 'JSON.parse(require("fs").readFileSync(0, "utf8")).version')"
if [ "$PACKED" != "$NPM_VERSION" ]; then
  echo "release.tgz has ${PACKED}, expected ${NPM_VERSION}" >&2
  exit 1
fi

NPM_AUTH_CONFIG="$(mktemp)"
trap 'rm -f "$NPM_AUTH_CONFIG"' EXIT
chmod 600 "$NPM_AUTH_CONFIG"
printf '@safetyculture:registry=https://npm.pkg.github.com\n//npm.pkg.github.com/:_authToken=%s\n' "$GITHUB_TOKEN" >"$NPM_AUTH_CONFIG"
export NPM_CONFIG_USERCONFIG="$NPM_AUTH_CONFIG"

if npm view "${PACKAGE_NAME}@${NPM_VERSION}" version >/dev/null 2>&1; then
  echo "${PACKAGE_NAME}@${NPM_VERSION} already published; skipping"
  exit 0
fi

# Prints the output of npm view, or nothing if the package is not published
# yet. Fails on any other error, so a registry outage stops the job.
registry_view() {
  local out err status
  err="$(mktemp)"
  set +o errexit
  out="$(npm view "$@" 2>"$err")"
  status=$?
  set -o errexit
  if [ "$status" -ne 0 ]; then
    if grep -q 'E404' "$err"; then
      rm -f "$err"
      return 0
    fi
    cat "$err" >&2
    rm -f "$err"
    return 1
  fi
  rm -f "$err"
  printf '%s' "$out"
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

if [ "$BUILDKITE_BRANCH" = "$DEFAULT_BRANCH" ]; then
  DIST_TAG="latest"
  LATEST="$(registry_view "$PACKAGE_NAME" dist-tags.latest)"
  if [ -n "$LATEST" ] && version_gt "$LATEST" "$NPM_VERSION"; then
    DIST_TAG="superseded"
    echo "latest is already ${LATEST}; publishing ${NPM_VERSION} without moving it"
  fi
else
  DIST_TAG="preview-$(printf '%s' "$BUILDKITE_BRANCH" | tr -c '0-9A-Za-z-' '-')"
fi

echo "--- :npm: Publishing ${PACKAGE_NAME}@${NPM_VERSION} (dist-tag ${DIST_TAG})"
npm publish ./release.tgz --ignore-scripts --tag "$DIST_TAG"

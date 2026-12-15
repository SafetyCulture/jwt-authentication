#!/usr/bin/env bash
# Computes the release version and stores it in the release-version meta-data
# for the pack and publish steps, or "none" when there is nothing to release.
#
# On the default branch it releases only the tested commit: if the branch has
# moved on, the newer build releases instead. It keeps above the newest version
# in the registry and skips versions already there, records the version in
# package.json, and has the release bot commit it and tag the commit through the
# GitHub API, so the commit is signed and only lands if the branch is still at
# the tested commit. It runs no dependency code: npm is only used with
# --ignore-scripts or to query the registry, and nothing is installed.
# GH_RELEASE_TOKEN (releaser) and GITHUB_TOKEN (releaser-packages) come from
# gh-authenticator and are only needed there.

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

nothing_to_release() {
  echo "$1"
  buildkite-agent meta-data set release-version none
  exit 0
}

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

if on_default_branch; then
  TESTED="$(git rev-parse HEAD)"
  git fetch --quiet origin "$BUILDKITE_BRANCH"
  TIP="$(git rev-parse FETCH_HEAD)"
  if [ "$TIP" != "$TESTED" ]; then
    TIP_TAG="$(git tag --points-at "$TIP" | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | head -n 1 || true)"
    if [ -n "$TIP_TAG" ] && [ "$(git rev-parse "${TIP}^")" = "$TESTED" ]; then
      echo "${TIP_TAG} was already released from this build's commit; the publish step re-checks it"
      buildkite-agent meta-data set release-version "$TIP_TAG"
      exit 0
    fi
    nothing_to_release "${BUILDKITE_BRANCH} has moved past the tested commit ${TESTED}; a newer build releases it"
  fi
  git checkout --quiet -B "$BUILDKITE_BRANCH" "$TESTED"
fi

set +o errexit
VERSION="$(bash "$SCRIPT_DIR/auto-version.sh")"
status=$?
set -o errexit

if [ "$status" -eq 3 ]; then
  if ! on_default_branch; then
    nothing_to_release "No commits since the last release; nothing to preview"
  fi
  VERSION="$(bash "$SCRIPT_DIR/auto-version.sh" --latest-tag)"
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
: "${GITHUB_TOKEN:?GITHUB_TOKEN is not set}"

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

NPM_AUTH_CONFIG="$(mktemp)"
trap 'rm -f "$NPM_AUTH_CONFIG"' EXIT
chmod 600 "$NPM_AUTH_CONFIG"
printf '@safetyculture:registry=https://npm.pkg.github.com\n//npm.pkg.github.com/:_authToken=%s\n' "$GITHUB_TOKEN" >"$NPM_AUTH_CONFIG"
export NPM_CONFIG_USERCONFIG="$NPM_AUTH_CONFIG"

PACKAGE_NAME="$(node -p 'require("./package.json").name')"
PUBLISHED_MAX="$(registry_view "$PACKAGE_NAME" versions --json | node -e '
let s = "";
process.stdin.on("data", (d) => (s += d)).on("end", () => {
  let v = [];
  try { v = [].concat(JSON.parse(s || "[]")); } catch {}
  const stable = v.filter((x) => /^\d+\.\d+\.\d+$/.test(x));
  stable.sort((a, b) => a.split(".").map(Number).reduce((c, n, i) => c || n - b.split(".").map(Number)[i], 0));
  console.log(stable.pop() || "");
});')"
if [ -n "$PUBLISHED_MAX" ] && ! version_gt "${VERSION#v}" "$PUBLISHED_MAX"; then
  IFS=. read -r major minor patch <<<"$PUBLISHED_MAX"
  VERSION="v${major}.${minor}.$((patch + 1))"
  echo "The registry already has ${PUBLISHED_MAX}; releasing ${VERSION} so latest never moves back"
fi
while npm view "${PACKAGE_NAME}@${VERSION#v}" version >/dev/null 2>&1; do
  IFS=. read -r major minor patch <<<"${VERSION#v}"
  echo "${PACKAGE_NAME}@${VERSION#v} is already in the registry; trying the next patch"
  VERSION="v${major}.${minor}.$((patch + 1))"
done
NPM_VERSION="${VERSION#v}"

echo "--- :github: Recording ${NPM_VERSION} in package.json and tagging ${VERSION}"
npm version --no-git-tag-version --allow-same-version --ignore-scripts "$NPM_VERSION" >/dev/null
CHANGED=()
for file in package.json package-lock.json; do
  if [ -f "$file" ] && ! git diff --quiet -- "$file"; then
    CHANGED+=("$file")
  fi
done

set +o errexit
RELEASE_SHA="$(
  GH_TOKEN="$GH_RELEASE_TOKEN" \
    GITHUB_REPOSITORY="$(printf '%s' "${BUILDKITE_REPO#*github.com[:/]}" | sed 's/\.git$//')" \
    BRANCH="$BUILDKITE_BRANCH" \
    HEAD_OID="$TESTED" \
    MESSAGE="${NPM_VERSION} [skip ci]" \
    BODY="Released by ${BUILDKITE_BUILD_URL:-Buildkite}" \
    node "$SCRIPT_DIR/release-commit.mjs" "$VERSION" "${CHANGED[@]}"
)"
status=$?
set -o errexit
if [ "$status" -eq 3 ]; then
  nothing_to_release "${BUILDKITE_BRANCH} moved on while releasing; a newer build releases it"
elif [ "$status" -ne 0 ]; then
  exit "$status"
fi
echo "Tagged ${VERSION} at ${RELEASE_SHA}"

buildkite-agent meta-data set release-version "$VERSION"

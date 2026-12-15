#!/usr/bin/env bash

set -o nounset
set -o errexit
set -o pipefail

: "${GITHUB_TOKEN:?GITHUB_TOKEN must be provided by the gh-authenticator releaser-packages plugin}"

PACKAGE_JSON_PATH="package.json"
REPO_URL="https://github.com/SafetyCulture/jwt-authentication.git"

is_default_branch() {
  [ "$BUILDKITE_BRANCH" = master ] || [ "$BUILDKITE_BRANCH" = main ]
}

# Prints the first version field of the package.json passed on stdin.
read_version() {
  awk -F\" '/"version":/ {print $4; exit;}'
}

# Prints -1, 0 or 1 when $1 is lower than, equal to or higher than $2.
# Handles plain MAJOR.MINOR.PATCH versions only.
semver_compare() {
  local -a a b
  local i
  IFS=. read -r -a a <<<"$1"
  IFS=. read -r -a b <<<"$2"
  for i in 0 1 2; do
    if [ "${a[i]:-0}" -lt "${b[i]:-0}" ]; then
      echo -1
      return
    fi
    if [ "${a[i]:-0}" -gt "${b[i]:-0}" ]; then
      echo 1
      return
    fi
  done
  echo 0
}

semver_bump_patch() {
  local -a v
  IFS=. read -r -a v <<<"$1"
  echo "${v[0]:-0}.${v[1]:-0}.$((${v[2]:-0} + 1))"
}

git fetch origin master main 2>/dev/null || true
if is_default_branch; then
  git fetch origin "$BUILDKITE_BRANCH"
  git checkout "$BUILDKITE_BRANCH"
  git pull origin "$BUILDKITE_BRANCH"
fi

OLD_VERSION=""
for ref in origin/master origin/main; do
  if OLD_VERSION="$(git show "${ref}:${PACKAGE_JSON_PATH}" 2>/dev/null | read_version)" && [ -n "$OLD_VERSION" ]; then
    break
  fi
done
OLD_VERSION="${OLD_VERSION:-0.0.0}"
NEW_VERSION="$(read_version <"$PACKAGE_JSON_PATH")"
NEW_VERSION="${NEW_VERSION:-0.0.0}"

if [ "$(semver_compare "$OLD_VERSION" "$NEW_VERSION")" -ge 0 ]; then
  NEW_VERSION="$(semver_bump_patch "$OLD_VERSION")"
fi

TAG_ARGS=()
if ! is_default_branch; then
  BRANCH_ID="$(printf '%s' "$BUILDKITE_BRANCH" | tr -c '0-9A-Za-z-' '-')"
  NEW_VERSION="${NEW_VERSION}-pre-${BRANCH_ID}.$(printf '%s' "$BUILDKITE_COMMIT" | cut -c 1-8)"
  TAG_ARGS=(--tag "$BRANCH_ID")
fi

echo "--- Publishing version ${NEW_VERSION} to GitHub registry"

NPM_USERCONFIG="$(mktemp)"
trap 'rm -f "$NPM_USERCONFIG"' EXIT
printf '%s\n' \
  "@safetyculture:registry=https://npm.pkg.github.com" \
  "//npm.pkg.github.com/:_authToken=${GITHUB_TOKEN}" >"$NPM_USERCONFIG"
export NPM_CONFIG_USERCONFIG="$NPM_USERCONFIG"

PACKAGE_NAME="$(node -p "require('./package.json').name")"

npm --no-git-tag-version --allow-same-version version "$NEW_VERSION"
if npm view "${PACKAGE_NAME}@${NEW_VERSION}" version >/dev/null 2>&1; then
  echo "${PACKAGE_NAME}@${NEW_VERSION} already published; skipping"
else
  npm publish "${TAG_ARGS[@]}"
fi

if is_default_branch; then
  : "${GH_RELEASE_TOKEN:?GH_RELEASE_TOKEN must be provided by the gh-authenticator releaser plugin}"

  export GIT_COMMITTER_NAME="$BUILDKITE_BUILD_CREATOR"
  export GIT_COMMITTER_EMAIL="$BUILDKITE_BUILD_CREATOR_EMAIL"
  git commit -am "${NEW_VERSION} [skip ci]" --author="${BUILDKITE_BUILD_CREATOR} <${BUILDKITE_BUILD_CREATOR_EMAIL}>"

  push_url="https://x-access-token:${GH_RELEASE_TOKEN}@${REPO_URL#https://}"
  git push "$push_url" "HEAD:${BUILDKITE_BRANCH}"

  git tag "v${NEW_VERSION}"
  git push "$push_url" "v${NEW_VERSION}"
fi

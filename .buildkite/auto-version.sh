#!/bin/bash
# Prints the next release version from the Conventional Commits since the last
# vX.Y.Z tag reachable from HEAD.
#
# Vendored from SafetyCulture/APISchema scripts/version/auto-version.sh, itself
# derived from SafetyCulture/pipeline-buildkite-plugin. Same policy as APISchema:
# breaking changes bump minor. For a major, set package.json to X.0.0; the
# release step releases a package.json version that has no tag yet.
#
#   feat: / feat(scope):              -> minor
#   type!: / BREAKING CHANGE          -> minor
#   anything else                     -> patch
#
# On the default branch: vX.Y.Z
# On any other branch:   vX.Y.Z-preview.<branch-slug>.g<sha8>
#
# Exits 3 when there are no commits since the last release tag.
# With --latest-tag, prints the latest release tag reachable from HEAD instead.

set -o errexit
set -o nounset
set -o pipefail

SEMVER_REGEX='^v([0-9]+)\.([0-9]+)\.([0-9]+)(-([0-9A-Za-z.-]+))?(\+([0-9A-Za-z.-]+))?$'

# Resolve the repo's default branch so this works whether it is `master` or
# `main`. In CI the Buildkite agent injects
# BUILDKITE_PIPELINE_DEFAULT_BRANCH, the pipeline's configured default branch
# and the canonical source for it. The RELEASE_BRANCH env override still wins
# (tests rely on it), and `main` is the final fallback for local runs; set
# RELEASE_BRANCH if the default branch you are targeting is not `main`.
RELEASE_BRANCH="${RELEASE_BRANCH:-${BUILDKITE_PIPELINE_DEFAULT_BRANCH:-main}}"

find_latest_release_tag() {
  # Use git describe to find the most-recent stable release tag reachable from
  # HEAD, so an older but higher tag on another line of history is ignored.
  # Prints nothing when there is no release tag.
  #
  # --match limits to vX.Y.Z shape. --exclude drops pre-release/build-metadata
  # suffixes (vX.Y.Z-rc.1, vX.Y.Z+build.42). The glob also admits names such as
  # v1.2.3docs, so those are excluded one by one until a strict match is found.
  local tag
  local -a excludes=(--exclude='v*-*' --exclude='v*+*')
  while :; do
    tag=$(git describe --tags --abbrev=0 --match='v[0-9]*.[0-9]*.[0-9]*' "${excludes[@]}" 2>/dev/null || true)
    if [[ -z "${tag}" || "${tag}" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      break
    fi
    excludes+=(--exclude="${tag}")
  done
  echo "${tag}"
}

# Determine bump from commit messages on stdin. Accepts the delimited format
# `git log --pretty=format:"---COMMIT_DELIMITER---%n%B"`.
#
# Never returns "major". `feat!:` and `BREAKING CHANGE` produce "minor".
determine_bump() {
  local bump="patch"
  local line
  local has_delimiters=false
  local is_subject=true

  while IFS= read -r line || [[ -n "${line}" ]]; do
    if [[ "${line}" == "---COMMIT_DELIMITER---" ]]; then
      has_delimiters=true
      is_subject=true
      continue
    fi

    if [[ "${is_subject}" == true ]] && [[ "${has_delimiters}" == true ]] && [[ -z "${line}" ]]; then
      continue
    fi

    if [[ "${line}" =~ BREAKING[\ -]CHANGE ]]; then
      bump="minor"
      continue
    fi

    if [[ "${is_subject}" == true ]]; then
      if [[ "${has_delimiters}" == true ]]; then
        is_subject=false
      fi

      # type(scope)!: -> minor
      if [[ "${line}" =~ ^[a-zA-Z]+(\(.+\))?!: ]]; then
        bump="minor"
        continue
      fi

      # feat(scope): -> minor
      if [[ "${line}" =~ ^[fF][eE][aA][tT](\(.+\))?: ]]; then
        bump="minor"
      fi
    fi
  done

  echo "${bump}"
}

apply_bump() {
  local version="$1" bump="$2"

  version="${version#v}"
  version="${version%%[-+]*}"
  local major="${version%%.*}"
  local rest="${version#*.}"
  local minor="${rest%%.*}"
  local patch="${rest#*.}"

  case "${bump}" in
    minor)
      minor=$((minor + 1))
      patch=0
      ;;
    patch)
      patch=$((patch + 1))
      ;;
    *)
      echo "Error: unsupported bump type '${bump}' (this script never produces 'major')" >&2
      exit 1
      ;;
  esac

  echo "v${major}.${minor}.${patch}"
}

branch_slug() {
  local branch="$1"
  local slug
  slug=$(echo "${branch}" | sed 's/[^0-9A-Za-z-]/-/g' | sed 's/--*/-/g' | sed 's/^-//;s/-$//')
  # A semver identifier that is all digits must not have a leading zero, and an
  # empty one is invalid, so the slug always starts with a letter.
  case "${slug}" in
    [A-Za-z]*) echo "${slug}" ;;
    *) echo "b${slug}" ;;
  esac
}

auto_version_main() {
  local latest_tag base
  latest_tag=$(find_latest_release_tag)
  base="${latest_tag:-v0.0.0}"

  if [[ ! "${base}" =~ ${SEMVER_REGEX} ]]; then
    echo "Error: latest tag '${latest_tag}' does not match semver2 format" >&2
    exit 1
  fi

  local commit_count
  if [[ -z "${latest_tag}" ]]; then
    commit_count=$(git rev-list HEAD --count 2>/dev/null || echo "0")
  else
    commit_count=$(git rev-list "${latest_tag}..HEAD" --count 2>/dev/null || echo "0")
  fi

  if [[ "${commit_count}" -eq 0 ]]; then
    if [[ -z "${latest_tag}" ]]; then
      echo "v0.0.1"
      return
    fi
    echo "No commits since ${latest_tag}" >&2
    exit 3
  fi

  local bump
  if [[ -z "${latest_tag}" ]]; then
    bump=$(git log --pretty=format:"---COMMIT_DELIMITER---%n%B" | determine_bump)
  else
    bump=$(git log "${latest_tag}..HEAD" --pretty=format:"---COMMIT_DELIMITER---%n%B" | determine_bump)
  fi

  apply_bump "${base}" "${bump}"
}

auto_version() {
  local version
  version=$(auto_version_main)

  local branch="${BUILDKITE_BRANCH:-$(git rev-parse --abbrev-ref HEAD)}"
  if [[ "${branch}" != "${RELEASE_BRANCH}" ]]; then
    local slug
    slug=$(branch_slug "${branch}")
    local sha
    sha=$(git rev-parse --short=8 "${BUILDKITE_COMMIT:-HEAD}")
    version="${version}-preview.${slug}.g${sha}"
  fi

  echo "${version}"
}

if [[ "${BATS_TEST_SOURCED:-}" != "1" ]]; then
  if [[ "${1:-}" == "--latest-tag" ]]; then
    find_latest_release_tag
  else
    auto_version
  fi
fi

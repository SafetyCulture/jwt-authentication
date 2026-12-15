#!/usr/bin/env bash

set -o nounset
set -o errexit
set -o pipefail

echo "--- Install dependencies"
npm ci

echo "--- Run tests"
npm test

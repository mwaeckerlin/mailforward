#!/usr/bin/env bash
# Builds the mailforward image of this checkout under a tag of its own
# (mailforward-test:<hash of the checkout path>, named by tests/docker-compose.yml
# in the same build), runs the given test scripts of tests/ on exactly that
# image and removes that tag when it is done. No other checkout builds or
# removes this tag, and the shared tag mwaeckerlin/mailforward stays untouched.
#
# Usage: tests/with-image.sh <test script of tests/>...
set -uo pipefail
cd "$(dirname "$0")/.."

E2E_OWNER="$(printf '%s' "$(pwd)" | sha256sum | cut -c1-8)"
export E2E_OWNER
export COMPOSE_PROJECT_NAME="mailforward-test-${E2E_OWNER}"
IMAGE="mailforward-test:${E2E_OWNER}"
COMPOSE=(docker compose -f docker-compose.yml -f tests/docker-compose.yml)

# one run of this checkout at a time: the tag belongs to it
exec 9> "${E2E_LOCK_DIR:-${TMPDIR:-/tmp}}/mailforward-test-${E2E_OWNER}.lock"
if ! flock -n 9; then
    echo "FAIL  another test run of this checkout builds or uses ${IMAGE}"
    exit 1
fi

# the lock is held from the build to the removal of the tag; a run that passed
# fails when the tag cannot be looked up or removed, an empty listing means
# the image is absent, and a failed run keeps its status
remove_image() {
    local status=$? listing
    trap - EXIT
    if ! listing=$(docker image ls --quiet --filter "reference=${IMAGE}" 2>&1); then
        echo "FAIL  the image ${IMAGE} could not be looked up: ${listing}" >&2
        [[ ${status} -eq 0 ]] && status=1
    elif [[ -n "${listing}" ]] && ! docker image rm "${IMAGE}" > /dev/null; then
        echo "FAIL  ${IMAGE} could not be removed" >&2
        [[ ${status} -eq 0 ]] && status=1
    fi
    exit "${status}"
}
trap remove_image EXIT

echo "==> Building ${IMAGE}"
"${COMPOSE[@]}" build mailforward || exit 1

STATUS=0
for script in "$@"; do
    bash "tests/${script}" "${IMAGE}" || STATUS=1
done
exit "${STATUS}"

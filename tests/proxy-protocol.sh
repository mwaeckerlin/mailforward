#!/usr/bin/env bash
# PROXY protocol listener: PROXY_PROTOCOL=yes opens 10025 beside 25. It
# accepts only a connection that starts with a PROXY header v1 or v2,
# and postfix then works with the client address from the header. Port
# 25 stays as it is. Any value but yes or no stops the start.
#
# Each case starts the image with its ports published on 127.0.0.1 and
# talks SMTP from this host over bash's /dev/tcp, so the source address
# postfix sees is the docker gateway. Every client address in a header
# comes from 203.0.113.0/24 (TEST-NET-3, RFC 5737), so a log line that
# names one can only come from the header. `--pull=never` tests the
# local build.
#
# Usage: tests/proxy-protocol.sh IMAGE

set -uo pipefail
# postfix closes a connection without a valid header, and the QUIT the
# test sends afterwards then writes to a closed socket: that write must
# fail, never end the test run with SIGPIPE
trap '' PIPE

IMAGE="${1:-mwaeckerlin/mailforward}"

PASS=0
FAIL=0
declare -a FAILED_NAMES
declare -a CONTAINERS

_pass() { PASS=$((PASS + 1)); echo "  PASS  $1"; }
_fail() { FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); echo "  FAIL  $1: $2"; }

# Only a container that this invocation created is carried on, by its id: a
# docker command that creates a container prints its 64-hex id as the last
# line, anything else is a failure and removes nothing.
_created_id() {
    local last="${1##*$'\n'}"
    [[ "${last}" =~ ^[0-9a-f]{64}$ ]] && CID="${last}" || CID=""
    [[ -n "${CID}" ]]
}

# a container that cannot be removed fails the run: it would stay behind
_cleanup() {
    local status=$? output
    trap - EXIT
    if [[ ${#CONTAINERS[@]} -gt 0 ]] && ! output=$(docker rm -f "${CONTAINERS[@]}" 2>&1); then
        echo "FAIL  the containers ${CONTAINERS[*]} could not be removed: ${output}" >&2
        [[ ${status} -eq 0 ]] && status=1
    fi
    exit "${status}"
}
trap _cleanup EXIT

_image_exists() {
    if docker image inspect "${IMAGE}" > /dev/null 2>&1; then
        return 0
    fi
    _fail "image_exists" "image not built — run 'npm run build' first"
    return 1
}

# One connection to a published port of the container: sends the given
# bytes first (a printf format: a PROXY header, a command or nothing),
# prints the first line the server answers and ends with QUIT. Prints
# nothing when the server closes the connection without a word or stays
# silent for the given seconds (default 30).
_first_line() {
    local port="$1" bytes="$2" wait="${3:-30}" address line=""
    address="$(docker port "${CID}" "${port}/tcp" 2>/dev/null)"
    address="${address%%$'\n'*}"
    exec 3<> "/dev/tcp/${address%:*}/${address##*:}" || return 0
    printf "${bytes}" >&3 2>/dev/null
    read -t "${wait}" -r line <&3
    printf 'QUIT\r\n' >&3 2>/dev/null
    exec 3<&-
    echo "${line%$'\r'}"
}

# Waits until port 25 greets, 30 tries of at most 10 seconds each, and
# shows the container log when it never does.
_wait_greeting() {
    local name="$1" i
    for i in $(seq 1 30); do
        if [[ "$(_first_line 25 "" 10 2>/dev/null)" == 220* ]]; then
            return 0
        fi
        sleep 1
    done
    _fail "${name}_started" "port 25 never greeted: $(docker logs "${CID}" 2>&1)"
    return 1
}

# Start the image with port 25 and the PROXY port published on
# 127.0.0.1; sets CID once port 25 greets.
_start() {
    local name="$1" output
    shift
    if ! output=$(docker run -d --pull=never \
              -p 127.0.0.1::25 -p 127.0.0.1::10025 \
              -e MAILHOST=mail.example.com \
              -e MAPPINGS="forward@example.com sink@example.org" \
              "$@" "${IMAGE}" 2>&1) || ! _created_id "${output}"; then
        CID=""
        _fail "${name}_started" "the container could not be started: ${output}"
        return 1
    fi
    CONTAINERS+=("${CID}")
    _wait_greeting "${name}"
}

# The SMTP greeting of this container after the given bytes.
_expect_greeting() {
    local name="$1" port="$2" bytes="$3" line
    line="$(_first_line "${port}" "${bytes}")"
    if [[ "${line}" == "220 mail.example.com"* ]]; then
        _pass "${name}"
    else
        _fail "${name}" "no greeting on ${port}: '${line}' / log: $(docker logs --tail 20 "${CID}" 2>&1)"
    fi
}

# No greeting: the server closes the connection or never answers.
_expect_no_greeting() {
    local name="$1" port="$2" bytes="$3" line
    line="$(_first_line "${port}" "${bytes}")"
    if [[ "${line}" == 220* ]]; then
        _fail "${name}" "port ${port} greeted: '${line}'"
    else
        _pass "${name}"
    fi
}

# postfix writes its log through postlogd, so a line appears a moment
# after the event: the log is read until it shows the line, at most 30
# times one second.
_expect_log() {
    local name="$1" want="$2" i log=""
    for i in $(seq 1 30); do
        log="$(docker logs "${CID}" 2>&1)"
        if [[ "${log}" == *"${want}"* ]]; then
            _pass "${name}"
            return 0
        fi
        sleep 1
    done
    _fail "${name}" "the log never shows '${want}': $(docker logs --tail 20 "${CID}" 2>&1)"
}

# One master.cf entry, as postconf prints it inside the container.
_entry() {
    docker exec "${CID}" /usr/sbin/postconf -M "$1" 2>/dev/null
}

_expect_entry() {
    local name="$1" service="$2" want="$3" got
    got="$(_entry "${service}")"
    if [[ "${got}" == *"${want}"* ]]; then
        _pass "${name}"
    else
        _fail "${name}" "${service} has no '${want}': '${got}'"
    fi
}

_expect_no_entry() {
    local name="$1" service="$2" got
    got="$(_entry "${service}")"
    if [[ -z "${got}" ]]; then
        _pass "${name}"
    else
        _fail "${name}" "${service} exists: '${got}'"
    fi
}

# PROXY header v1 (text) and v2 (binary: signature, version 2 PROXY,
# TCP over IPv4, 12 address bytes: source, destination, source port,
# destination port). 203.0.113.8 = cb 00 71 08, 192.0.2.1 = c0 00 02 01,
# 54321 = d4 31, 25 = 00 19.
V1_SMTP='PROXY TCP4 203.0.113.7 192.0.2.1 54321 25\r\n'
V2_SMTP='\x0d\x0a\x0d\x0a\x00\x0d\x0a\x51\x55\x49\x54\x0a\x21\x11\x00\x0c\xcb\x00\x71\x08\xc0\x00\x02\x01\xd4\x31\x00\x19'
V1_AFTER_RESTART='PROXY TCP4 203.0.113.9 192.0.2.1 54321 25\r\n'
NO_HEADER='EHLO client.example.com\r\n'

echo "==> PROXY protocol: listener beside the SMTP port"

_image_exists || { echo ""; echo "==> PROXY protocol results: 0 passed, 1 failed"; exit 1; }

if _start proxy_on -e PROXY_PROTOCOL=yes; then
    _expect_entry proxy_smtp_entry 10025/inet "smtpd_upstream_proxy_protocol=haproxy"

    _expect_greeting proxy_v1_greeting 10025 "${V1_SMTP}"
    _expect_log      proxy_v1_client_address "connect from unknown[203.0.113.7]"
    _expect_greeting proxy_v2_greeting 10025 "${V2_SMTP}"
    _expect_log      proxy_v2_client_address "connect from unknown[203.0.113.8]"

    _expect_no_greeting proxy_smtp_without_header 10025 "${NO_HEADER}"

    # the direct port stays without PROXY for the containers of the stack
    _expect_greeting direct_smtp_with_proxy_on 25 ""
    got="$(_entry smtp/inet)"
    if [[ -n "${got}" && "${got}" != *"_upstream_proxy_protocol"* ]]; then
        _pass direct_smtp_entry_unchanged
    else
        _fail direct_smtp_entry_unchanged "smtp/inet: '${got}'"
    fi

    # a restart configures the container again: the copy of the first
    # start is no smtpd service to be copied once more
    if OUT=$(docker restart "${CID}" 2>&1) && _wait_greeting proxy_restart; then
        _expect_no_entry proxy_restart_no_second_copy 20025/inet
        _expect_greeting proxy_restart_greeting 10025 "${V1_AFTER_RESTART}"
        _expect_log      proxy_restart_client_address "connect from unknown[203.0.113.9]"
    else
        _fail proxy_restart "the container did not restart: ${OUT:-}"
    fi
fi

if _start proxy_default; then
    _expect_no_entry default_no_smtp_proxy 10025/inet
    _expect_no_greeting default_proxy_port_closed 10025 "${V1_SMTP}"
    _expect_greeting    default_direct_smtp       25 ""
fi

# Anything but yes or no stops the start instead of guessing: the
# container ends with the error in its log, read until the container
# has stopped, at most 60 times one second.
if OUT=$(docker run -d --pull=never --network none \
        -e MAILHOST=mail.example.com -e PROXY_PROTOCOL=on "${IMAGE}" 2>&1) \
   && _created_id "${OUT}"; then
    CONTAINERS+=("${CID}")
    for i in $(seq 1 60); do
        [[ "$(docker inspect -f '{{.State.Running}}' "${CID}" 2>&1)" == false ]] && break
        sleep 1
    done
    RUNNING="$(docker inspect -f '{{.State.Running}}' "${CID}" 2>&1)"
    LOG="$(docker logs "${CID}" 2>&1)"
    if [[ "${RUNNING}" == false && "${LOG}" == *"invalid PROXY_PROTOCOL"* ]]; then
        _pass proxy_protocol_bad
    else
        _fail proxy_protocol_bad "the start did not refuse PROXY_PROTOCOL=on (running: ${RUNNING}): ${LOG}"
    fi
else
    _fail proxy_protocol_bad "the container could not be started: ${OUT}"
fi

echo ""
echo "==> PROXY protocol results: ${PASS} passed, ${FAIL} failed"
if [[ ${FAIL} -gt 0 ]]; then
    echo "==> Failed checks: ${FAILED_NAMES[*]}"
    exit 1
fi

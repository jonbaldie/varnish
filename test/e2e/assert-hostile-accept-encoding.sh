#!/usr/bin/env bash

set -euo pipefail

base_url="http://localhost:8081"
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$repo_root/test/e2e/http-cache-assert.sh"

expect_accept_encoding() {
    local name="$1"
    local input="$2"
    local expected="$3"
    local url="${base_url}/echo-headers?case=${name}"

    printf 'Requesting %s with Accept-Encoding: %q...\n' "$name" "$input"
    http_request "$name" "$url" -H "Accept-Encoding: ${input}"
    assert_http_status "$name" 200 "${name} request"
    assert_cache_state "$name" MISS "${name} request"
    assert_body_field_equals \
        "$name" accept_encoding "$expected" "${name} origin request"
    echo "OK: ${name} reached origin as Accept-Encoding: ${expected}"
}

expect_accept_encoding "q0-no-space" \
    "gzip;q=0, deflate" "deflate"
expect_accept_encoding "q0-after-semicolon" \
    "gzip; q=0, deflate" "deflate"
expect_accept_encoding "q0-before-semicolon" \
    "gzip ;q=0, deflate" "deflate"
expect_accept_encoding "q0-before-semicolon-and-after" \
    "gzip ; q=0, deflate" "deflate"
expect_accept_encoding "q0-tab-after-semicolon" \
    "$(printf 'gzip ;\tq=0, deflate')" "deflate"
expect_accept_encoding "x-gzip-token" "x-gzip" "none"
expect_accept_encoding "x-deflate-token" "x-deflate" "none"
expect_accept_encoding "gzip-title-case" "Gzip" "gzip"
expect_accept_encoding "gzip-upper-case" "GZIP" "gzip"
expect_accept_encoding "deflate-title-case" "Deflate" "deflate"
expect_accept_encoding "deflate-upper-case" "DEFLATE" "deflate"
expect_accept_encoding "gzip-q0-upper-q-deflate" "gzip; Q=0, deflate" "deflate"
expect_accept_encoding "deflate-q0-upper-q" "deflate; Q=0" "none"
expect_accept_encoding "title-gzip-q0-upper-q-deflate" "Gzip; Q=0, Deflate" "deflate"
expect_accept_encoding "gzip-q0-upper-q-decimal" "gzip; Q=0.0, deflate" "deflate"
expect_accept_encoding "gzip-q0-spaces-around-equals" "gzip; q = 0, deflate" "deflate"
expect_accept_encoding "gzip-q0-upper-q-spaces-around-equals" "gzip; Q = 0, deflate" "deflate"
expect_accept_encoding "gzip-q0-only" "gzip; Q=0" "none"
expect_accept_encoding "deflate-q0-decimal" "deflate; Q=0.00" "none"
expect_accept_encoding "both-q0" "gzip; Q=0, deflate; Q=0" "none"
expect_accept_encoding "mixed-case-gzip-deflate" "Gzip, Deflate" "gzip"
expect_accept_encoding "mixed-case-deflate-gzip" "DEFLATE, GZIP" "gzip"
expect_accept_encoding "weird-case-gzip" "gZiP" "gzip"
expect_accept_encoding "weird-case-deflate" "dEfLaTe" "deflate"
expect_accept_encoding "wildcard" "*" "gzip"
expect_accept_encoding "deflate-q0-wildcard" "deflate;q=0, *" "gzip"
expect_accept_encoding "gzip-q0-wildcard" "gzip;q=0, *" "none"
expect_refusal() {
    local name="$1" input="$2" url="${base_url}/encoding-article?case=$1"
    for attempt in 1 2; do
        http_request "${name}-${attempt}" "$url" -H "Accept-Encoding: ${input}"
        assert_http_status "${name}-${attempt}" 406 "${name} refusal"
        if [ "$(response_header_value "${name}-${attempt}" X-Cache || true)" = HIT ]; then
            fail_response_assertion "${name} refusal must not be a HIT" "${name}-${attempt}"
        fi
    done
}

# Prime an identity object first; refusal must not hit it or create a usable one.
http_request identity-prime "${base_url}/encoding-article?case=identity-refused"
assert_http_status identity-prime 200 'identity prime'
http_request identity-prime-hit "${base_url}/encoding-article?case=identity-refused"
assert_cache_state identity-prime-hit HIT 'identity prime'
expect_refusal identity-refused 'identity;q=0, *;q=0'
expect_refusal wildcard-refused 'gzip;q=0, *;q=0'
http_request cold-after "${base_url}/encoding-article?case=wildcard-refused"
assert_cache_state cold-after MISS 'identity after refused requests'
assert_http_status cold-after 200 'identity after refused requests'
[ -z "$(response_header_value cold-after Content-Encoding || true)" ] || fail_response_assertion 'identity must be unencoded' cold-after
http_request split-header "${base_url}/encoding-article?case=split-header" -H 'Accept-Encoding: *;q=0' -H 'Accept-Encoding: gzip'
assert_http_status split-header 200 'split encoding header'
[ "$(response_header_value split-header Content-Encoding || true)" = gzip ] || fail_response_assertion 'split header must serve gzip' split-header
[ "$(response_header_value split-header X-Origin-AE || true)" = gzip ] || fail_response_assertion 'split header must reach origin as gzip' split-header
http_request unsafe-refusal "${base_url}/echo-headers?case=unsafe-refusal" -X POST -H 'Accept-Encoding: identity;q=0, *;q=0'
assert_http_status unsafe-refusal 200 'unsafe request passes to origin'
expect_accept_encoding "wildcard-deflate" "identity;q=0, gzip;q=0, *;q=0.5" "deflate"
expect_refusal wildcard-only '*;q=0'
expect_refusal identity-decimal 'IdEnTiTy ; Q = 0.00'
expect_refusal wildcard-decimal 'gzip;q=0, * ; Q = 0.0'
expect_accept_encoding "identity-explicit" "identity" "none"
expect_accept_encoding "identity-positive" "identity;q=0.5, *;q=0" "none"
expect_accept_encoding "br-identity" "br" "none"
expect_accept_encoding "gzip-despite-identity-refusal" "identity;q=0, *;q=0, gzip" "gzip"
expect_accept_encoding "deflate-despite-identity-refusal" "identity;q=0, *;q=0, deflate" "deflate"

echo "=== ACCEPT-ENCODING ASSERTIONS PASSED ==="

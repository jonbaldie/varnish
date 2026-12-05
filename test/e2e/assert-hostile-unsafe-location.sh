#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source "$repo_root/test/e2e/http-cache-assert.sh"

base_url="http://localhost:8091"

# Prime the target URL, confirm it is cached, mutate through a second URL
# whose response references the target, then verify the referenced target
# was invalidated (RFC 9111 §4.4).
#
# Arguments:
#   $1 prefix      unique step-name prefix
#   $2 method      unsafe method for the mutating request
#   $3 create_path mutation endpoint path (with query)
#   $4 target_path referenced target path (with query)
#   $5 ref_header  response header carrying the reference (Location or Content-Location)
#   $6 expected_ref expected value of the reference header
#   $7 expected_status status code of the mutating response
run_referenced_invalidation_case() {
    local prefix="$1"
    local method="$2"
    local create_path="$3"
    local target_path="$4"
    local ref_header="$5"
    local expected_ref="$6"
    local expected_status="$7"
    local first_id

    http_request "${prefix}-first" "${base_url}${target_path}"
    assert_http_status "${prefix}-first" 200 "first GET of ${prefix} target"
    assert_cache_state "${prefix}-first" MISS "first GET of ${prefix} target"
    first_id="$(assert_origin_request_id_present "${prefix}-first" "first GET of ${prefix} target")"

    http_request "${prefix}-second" "${base_url}${target_path}"
    assert_http_status "${prefix}-second" 200 "second GET of ${prefix} target"
    assert_cache_state "${prefix}-second" HIT "second GET of ${prefix} target"
    assert_same_origin_request_id "${prefix}-second" "$first_id" "second GET of ${prefix} target"

    http_request "${prefix}-mutation" "${base_url}${create_path}" -X "$method"
    assert_http_status "${prefix}-mutation" "$expected_status" "${method} ${prefix} mutation"
    assert_header_contains "${prefix}-mutation" "$ref_header" "$expected_ref" "${method} ${prefix} mutation"
    assert_header_absent "${prefix}-mutation" X-Varnish-Cache-Ref-Host "${method} ${prefix} mutation"
    assert_header_absent "${prefix}-mutation" X-Varnish-Cache-Ref-URL "${method} ${prefix} mutation"
    assert_header_absent "${prefix}-mutation" X-Varnish-Cache-Ref-Path "${method} ${prefix} mutation"
    assert_header_absent "${prefix}-mutation" X-Varnish-Cache-Ref-Query "${method} ${prefix} mutation"
    if [[ "$expected_ref" == *" "* || "$expected_ref" == *$'\t'* ]]; then
        assert_no_vcl_errors "${method} ${ref_header} reference containing unencoded whitespace"
    fi

    http_request "${prefix}-after" "${base_url}${target_path}"
    assert_http_status "${prefix}-after" 200 "GET ${prefix} target after ${method}"
    assert_cache_state "${prefix}-after" MISS "GET ${prefix} target after ${method}"
    assert_different_origin_request_id "${prefix}-after" "$first_id" "GET ${prefix} target after ${method}"
    echo "OK: successful ${method} invalidated the ${ref_header} referenced URI"
}

run_target_invalidation_case() {
    local prefix="$1"
    local method="$2"
    local target_path="$3"
    local mutation_status="$4"
    local expected_cache_state="$5"
    local first_id

    http_request "${prefix}-first" "${base_url}${target_path}"
    assert_http_status "${prefix}-first" 200 "first GET of ${prefix} target"
    assert_cache_state "${prefix}-first" MISS "first GET of ${prefix} target"
    first_id="$(assert_origin_request_id_present "${prefix}-first" "first GET of ${prefix} target")"

    http_request "${prefix}-second" "${base_url}${target_path}"
    assert_http_status "${prefix}-second" 200 "second GET of ${prefix} target"
    assert_cache_state "${prefix}-second" HIT "second GET of ${prefix} target"
    assert_same_origin_request_id "${prefix}-second" "$first_id" "second GET of ${prefix} target"

    if [[ "$method" == "HEAD" ]]; then
        http_request "${prefix}-mutation" "${base_url}${target_path}" -I
    else
        http_request "${prefix}-mutation" "${base_url}${target_path}" -X "$method"
    fi
    assert_http_status "${prefix}-mutation" "$mutation_status" "${method} ${prefix} mutation"
    if [[ "$method" != "GET" && "$method" != "HEAD" ]]; then
        assert_different_origin_request_id "${prefix}-mutation" "$first_id" "${method} ${prefix} mutation"
    fi

    http_request "${prefix}-after" "${base_url}${target_path}"
    assert_http_status "${prefix}-after" 200 "GET ${prefix} target after ${method}"
    assert_cache_state "${prefix}-after" "$expected_cache_state" "GET ${prefix} target after ${method}"
    if [[ "$expected_cache_state" == "MISS" ]]; then
        assert_different_origin_request_id "${prefix}-after" "$first_id" "GET ${prefix} target after ${method}"
    else
        assert_same_origin_request_id "${prefix}-after" "$first_id" "GET ${prefix} target after ${method}"
    fi
    echo "OK: ${method} target invalidation result was ${expected_cache_state}"
}

run_empty_path_query_invalidation_case() {
    local prefix="$1"
    local method="$2"
    local create_path="$3"
    local ref_header="$4"
    local expected_status="$5"
    local target_path="/?case=${case_id}-${prefix}"
    local cache_host="${prefix}-${case_id}.example.test:8091"
    local root_id
    local target_id
    local expected_ref="http://${cache_host}?case=${case_id}-${prefix}"

    http_request "${prefix}-root-first" "${base_url}/" \
        -H "Host: ${cache_host}"
    assert_http_status "${prefix}-root-first" 200 "first GET of root for ${prefix}"
    assert_cache_state "${prefix}-root-first" MISS "first GET of root for ${prefix}"
    root_id="$(assert_origin_request_id_present "${prefix}-root-first" "first GET of root for ${prefix}")"

    http_request "${prefix}-root-second" "${base_url}/" \
        -H "Host: ${cache_host}"
    assert_http_status "${prefix}-root-second" 200 "second GET of root for ${prefix}"
    assert_cache_state "${prefix}-root-second" HIT "second GET of root for ${prefix}"
    assert_same_origin_request_id "${prefix}-root-second" "$root_id" "second GET of root for ${prefix}"

    http_request "${prefix}-target-first" "${base_url}${target_path}" \
        -H "Host: ${cache_host}"
    assert_http_status "${prefix}-target-first" 200 "first GET of ${prefix} target"
    assert_cache_state "${prefix}-target-first" MISS "first GET of ${prefix} target"
    target_id="$(assert_origin_request_id_present "${prefix}-target-first" "first GET of ${prefix} target")"

    http_request "${prefix}-target-second" "${base_url}${target_path}" \
        -H "Host: ${cache_host}"
    assert_http_status "${prefix}-target-second" 200 "second GET of ${prefix} target"
    assert_cache_state "${prefix}-target-second" HIT "second GET of ${prefix} target"
    assert_same_origin_request_id "${prefix}-target-second" "$target_id" "second GET of ${prefix} target"

    http_request "${prefix}-mutation" \
        "${base_url}${create_path}?case=${case_id}-${prefix}" \
        -X "$method" \
        -H "Host: ${cache_host}"
    assert_http_status "${prefix}-mutation" "$expected_status" "${method} ${prefix} mutation"
    assert_header_contains "${prefix}-mutation" "$ref_header" "$expected_ref" "${method} ${prefix} mutation"
    assert_header_absent "${prefix}-mutation" X-Varnish-Cache-Ref-Host "${method} ${prefix} mutation"
    assert_header_absent "${prefix}-mutation" X-Varnish-Cache-Ref-URL "${method} ${prefix} mutation"

    http_request "${prefix}-root-after" "${base_url}/" \
        -H "Host: ${cache_host}"
    assert_http_status "${prefix}-root-after" 200 "GET root after ${method} ${prefix}"
    assert_cache_state "${prefix}-root-after" HIT "GET root after ${method} ${prefix}"
    assert_same_origin_request_id "${prefix}-root-after" "$root_id" "GET root after ${method} ${prefix}"

    http_request "${prefix}-target-after" "${base_url}${target_path}" \
        -H "Host: ${cache_host}"
    assert_http_status "${prefix}-target-after" 200 "GET ${prefix} target after ${method}"
    assert_cache_state "${prefix}-target-after" MISS "GET ${prefix} target after ${method}"
    assert_different_origin_request_id "${prefix}-target-after" "$target_id" "GET ${prefix} target after ${method}"
    echo "OK: ${method} invalidated ${ref_header} ${target_path} and preserved root"
}

run_variant_port_invalidation_case() {
    local prefix="$1"
    local create_path="$2"
    local variant_host="$3"
    local variant_scheme="$4"
    local case_suffix="$5"
    local target_path="/location-target?case=${case_id}-${case_suffix}"
    local first_id

    http_request "${prefix}-first" "${base_url}${target_path}" -H "Host: localhost"
    assert_http_status "${prefix}-first" 200 "first GET of ${prefix} target"
    assert_cache_state "${prefix}-first" MISS "first GET of ${prefix} target"
    first_id="$(assert_origin_request_id_present "${prefix}-first" "first GET of ${prefix} target")"

    http_request "${prefix}-second" "${base_url}${target_path}" -H "Host: localhost"
    assert_http_status "${prefix}-second" 200 "second GET of ${prefix} target"
    assert_cache_state "${prefix}-second" HIT "second GET of ${prefix} target"
    assert_same_origin_request_id "${prefix}-second" "$first_id" "second GET of ${prefix} target"

    http_request "${prefix}-mutation" \
        "${base_url}/${create_path}?case=${case_id}-${case_suffix}" \
        -X POST -H "Host: localhost"
    assert_http_status "${prefix}-mutation" 201 "POST ${prefix} mutation"
    assert_header_contains \
        "${prefix}-mutation" \
        Location \
        "${variant_scheme}://${variant_host}/location-target?case=${case_id}-${case_suffix}" \
        "POST ${prefix} mutation"
    assert_header_absent "${prefix}-mutation" X-Varnish-Cache-Ref-Host "POST ${prefix} mutation"
    assert_header_absent "${prefix}-mutation" X-Varnish-Cache-Ref-URL "POST ${prefix} mutation"

    http_request "${prefix}-after" "${base_url}${target_path}" -H "Host: localhost"
    assert_http_status "${prefix}-after" 200 "GET ${prefix} target after POST"
    assert_cache_state "${prefix}-after" MISS "GET ${prefix} target after POST"
    assert_different_origin_request_id "${prefix}-after" "$first_id" "GET ${prefix} target after POST"
    echo "OK: ${variant_host} Location invalidated the bare-host target"
}

run_relative_path_case() {
    local header="$1" reference="$2" target="$3" encoded_reference
    encoded_reference="$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$reference")"
    run_referenced_invalidation_case \
        "relative-${header}-${relative_case}" POST \
        "/dir/mutate?header=${header}&ref=${encoded_reference}&base=/ignored/directory" \
        "$target" "$header" "$reference" 201
    http_request relative-cleanup "${base_url}${target}" -X PURGE
    relative_case=$((relative_case + 1))
}

# A successful unsafe response whose reference must not invalidate the target.
run_relative_path_noop_case() {
    local header="$1" reference="$2" target="$3" prefix encoded_reference first_id
    prefix="relative-noop-${header}-${relative_case}"
    encoded_reference="$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$reference")"
    http_request "${prefix}-first" "${base_url}${target}"
    first_id="$(assert_origin_request_id_present "${prefix}-first" "first GET of ${prefix} target")"
    http_request "${prefix}-second" "${base_url}${target}"
    assert_cache_state "${prefix}-second" HIT "second GET of ${prefix} target"
    http_request "${prefix}-mutation" \
        "${base_url}/dir/mutate?header=${header}&ref=${encoded_reference}" -X POST
    assert_http_status "${prefix}-mutation" 201 "POST ${prefix} mutation"
    assert_header_contains "${prefix}-mutation" "$header" "$reference" "POST ${prefix} mutation"
    http_request "${prefix}-after" "${base_url}${target}"
    assert_cache_state "${prefix}-after" HIT "GET ${prefix} target after POST"
    assert_same_origin_request_id "${prefix}-after" "$first_id" "GET ${prefix} target after POST"
    echo "OK: ${header} ${reference} did not invalidate ${target}"
    http_request relative-noop-cleanup "${base_url}${target}" -X PURGE
    relative_case=$((relative_case + 1))
}

run_relative_path_cases() {
    local header reference unrelated_id relative_case=0
    # An unrelated object must survive ordinary same-host path resolution.
    http_request relative-unrelated-first "${base_url}/location-target?case=${case_id}-unrelated"
    unrelated_id="$(assert_origin_request_id_present relative-unrelated-first 'unrelated target')"
    for header in Location Content-Location; do
        run_relative_path_case "$header" "//localhost:8091/dir/item" /dir/item
        run_relative_path_case "$header" "//LOCALHOST:8091/a/../dir/item?next=/../literal#fragment" '/dir/item?next=/../literal'
        run_relative_path_noop_case "$header" "//other.example.test:8091/a/../dir/item" /dir/item
        run_relative_path_case "$header" "//localhost:8091?network=1#fragment" '/?network=1'
        for reference in item ./item ../dir/item a/../item ./a/../../dir/item; do
            run_relative_path_case "$header" "$reference" /dir/item
        done
        run_relative_path_case "$header" 'a/b/../..' /dir/
        run_relative_path_case "$header" 'a//..' /dir/a/
        run_relative_path_case "$header" ../../../item /item
        run_relative_path_case "$header" 'item?next=/../literal#fragment' '/dir/item?next=/../literal'
        run_relative_path_case "$header" 'item#fragment' /dir/item
        run_relative_path_case "$header" '/dir/item' /dir/item
        run_relative_path_case "$header" 'http://localhost:8091/dir/item' /dir/item
        # RFC 3986 §5.2.4 also applies to absolute and slash-relative paths.
        run_relative_path_case "$header" '/a/../dir/item' /dir/item
        run_relative_path_case "$header" '/a/b/../../dir/item' /dir/item
        run_relative_path_case "$header" '/dir/./item' /dir/item
        run_relative_path_case "$header" 'http://localhost:8091/a/../dir/item' /dir/item
        run_relative_path_case "$header" 'http://LOCALHOST:8091/a/b/../../dir/./item#f' /dir/item
        # Query dots are data, not navigation: exact ban, no host fallback.
        run_relative_path_case "$header" '/dir/item?next=/../literal' '/dir/item?next=/../literal'
        run_relative_path_case "$header" 'http://localhost:8091/dir/item?next=/./literal#f' \
            '/dir/item?next=/./literal'
        # A resolved cross-host reference has no authority here.
        run_relative_path_noop_case "$header" 'http://other.example.test:9999/a/../dir/item' /dir/item
    done
    http_request relative-unrelated-after "${base_url}/location-target?case=${case_id}-unrelated"
    assert_cache_state relative-unrelated-after HIT 'unrelated target after relative mutations'
    assert_same_origin_request_id relative-unrelated-after "$unrelated_id" 'unrelated target after relative mutations'

    # More nested navigation than VCL's bounded reducer must still invalidate.
    reference="$(printf 'a/%.0s' {1..12})$(printf '../%.0s' {1..12})item"
    for header in Location Content-Location; do
        run_relative_path_case "$header" "$reference" /dir/item
        run_relative_path_case "$header" "/${reference}" /item
        run_relative_path_case "$header" "http://localhost:8091/${reference}" /item
        run_relative_path_case "$header" "http://LocalHost:8091/${reference}" /item
    done

    # Deep cross-host navigation must not fall back to banning this host.
    http_request relative-deep-cross-unrelated-first "${base_url}/location-target?case=${case_id}-deep-cross"
    unrelated_id="$(assert_origin_request_id_present relative-deep-cross-unrelated-first 'deep cross-host unrelated target')"
    for header in Location Content-Location; do
        run_relative_path_noop_case "$header" "http://other.example.test:9999/${reference}" /item
    done
    http_request relative-deep-cross-unrelated-after "${base_url}/location-target?case=${case_id}-deep-cross"
    assert_cache_state relative-deep-cross-unrelated-after HIT 'unrelated target after deep cross-host references'
    assert_same_origin_request_id relative-deep-cross-unrelated-after "$unrelated_id" \
        'unrelated target after deep cross-host references'
}

case_id="$(openssl rand -hex 4)"
tab="$(printf '\t')"

echo "Testing successful unsafe-method target invalidation beyond the common verbs..."
run_target_invalidation_case \
    mkcol-target \
    MKCOL \
    "/location-target?case=${case_id}-mkcol-target" \
    200 \
    MISS

echo "Testing MKCOL Location and Content-Location reference invalidation..."
run_referenced_invalidation_case \
    mkcol-location \
    MKCOL \
    "/create-rel?case=${case_id}-mkcol-location" \
    "/location-target?case=${case_id}-mkcol-location" \
    "Location" \
    "/location-target?case=${case_id}-mkcol-location" \
    201
run_referenced_invalidation_case \
    mkcol-content-location \
    MKCOL \
    "/create-content-location?case=${case_id}-mkcol-content-location" \
    "/content-location-target?case=${case_id}-mkcol-content-location" \
    "Content-Location" \
    "/content-location-target?case=${case_id}-mkcol-content-location" \
    200

echo "Testing HTTPS request default port..."
for header in Location Content-Location; do
    prefix="network-https-request-port-${header}"
    target="/dir/item?case=${case_id}-${header}-https-port"
    http_request "${prefix}-first" "${base_url}${target}" -H 'Host: localhost:0443' -H 'X-Forwarded-Proto: https'
    first_id="$(assert_origin_request_id_present "${prefix}-first" 'HTTPS explicit-port target')"
    http_request "${prefix}-second" "${base_url}${target}" -H 'Host: localhost:0443' -H 'X-Forwarded-Proto: https'
    assert_cache_state "${prefix}-second" HIT 'primed HTTPS explicit-port target'
    ref="//localhost${target}"
    encoded_ref="$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$ref")"
    http_request "${prefix}-mutation" "${base_url}/dir/mutate?header=${header}&ref=${encoded_ref}" -X POST -H 'Host: localhost:0443' -H 'X-Forwarded-Proto: https'
    assert_http_status "${prefix}-mutation" 201 'HTTPS explicit-port mutation'
    assert_header_contains "${prefix}-mutation" "$header" "$ref" 'HTTPS explicit-port mutation'
    http_request "${prefix}-after" "${base_url}${target}" -H 'Host: localhost:0443' -H 'X-Forwarded-Proto: https'
    assert_cache_state "${prefix}-after" MISS 'HTTPS explicit-port target after mutation'
    assert_different_origin_request_id "${prefix}-after" "$first_id" 'HTTPS explicit-port target after mutation'
done

echo "Testing HTTPS network-path default port..."
for header in Location Content-Location; do
    prefix="network-https-${header}"
    target="/dir/item?case=${case_id}-${header}-https"
    http_request "${prefix}-first" "${base_url}${target}" -H 'Host: localhost' -H 'X-Forwarded-Proto: https'
    first_id="$(assert_origin_request_id_present "${prefix}-first" 'HTTPS target')"
    http_request "${prefix}-second" "${base_url}${target}" -H 'Host: localhost' -H 'X-Forwarded-Proto: https'
    assert_cache_state "${prefix}-second" HIT 'primed HTTPS target'
    ref="//localhost:0443${target}"
    encoded_ref="$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$ref")"
    http_request "${prefix}-mutation" "${base_url}/dir/mutate?header=${header}&ref=${encoded_ref}" -X POST -H 'Host: localhost' -H 'X-Forwarded-Proto: https'
    assert_http_status "${prefix}-mutation" 201 'HTTPS mutation'
    assert_header_contains "${prefix}-mutation" "$header" "$ref" 'HTTPS mutation'
    http_request "${prefix}-after" "${base_url}${target}" -H 'Host: localhost' -H 'X-Forwarded-Proto: https'
    assert_cache_state "${prefix}-after" MISS 'HTTPS target after mutation'
    assert_different_origin_request_id "${prefix}-after" "$first_id" 'HTTPS target after mutation'
done

echo "Testing relative-path references against the unsafe request directory..."
run_relative_path_cases

echo "Testing origin-forged reference working fields are ignored..."
forged_target="/dir/item"
http_request forged-purge "${base_url}${forged_target}" -X PURGE
http_request forged-first "${base_url}${forged_target}"
forged_id="$(assert_origin_request_id_present forged-first 'forged-field target')"
http_request forged-second "${base_url}${forged_target}"
assert_cache_state forged-second HIT 'second GET of forged-field target'
# mailto: matches no reference branch; only forged working fields could ban.
http_request forged-mutation \
    "${base_url}/dir/mutate?header=Location&ref=mailto%3Ax&extra_header=X-Varnish-Cache-Ref-Host&extra_value=localhost%3A8091&extra_header=X-Varnish-Cache-Ref-URL&extra_value=%2Fdir%2Fitem" \
    -X POST
assert_http_status forged-mutation 201 'POST with forged X-Varnish-Cache-Ref-* fields'
assert_header_absent forged-mutation X-Varnish-Cache-Ref-Host 'forged-field mutation'
assert_header_absent forged-mutation X-Varnish-Cache-Ref-URL 'forged-field mutation'
http_request forged-after "${base_url}${forged_target}"
assert_cache_state forged-after HIT 'forged-field target after forged mutations'
assert_same_origin_request_id forged-after "$forged_id" 'forged-field target after forged mutations'
http_request forged-cleanup "${base_url}${forged_target}" -X PURGE
echo "OK: origin-forged X-Varnish-Cache-Ref-* fields did not invalidate ${forged_target}"

echo "Testing safe methods and error responses do not invalidate the target..."
for method in GET HEAD OPTIONS TRACE; do
    method_slug="$(printf '%s' "$method" | tr '[:upper:]' '[:lower:]')"
    run_target_invalidation_case \
        "safe-${method_slug}" \
        "$method" \
        "/location-target?case=${case_id}-safe-${method_slug}" \
        200 \
        HIT
done
run_target_invalidation_case \
    mkcol-4xx \
    MKCOL \
    "/mutation-error-4xx?case=${case_id}-mkcol-4xx" \
    409 \
    HIT
run_target_invalidation_case \
    mkcol-5xx \
    MKCOL \
    "/mutation-error-5xx?case=${case_id}-mkcol-5xx" \
    500 \
    HIT

echo "Testing unencoded spaces in Location and Content-Location references..."
run_referenced_invalidation_case \
    space-query-post \
    POST \
    "/create-space-location?case=${case_id}-space-query" \
    "/location-target?search=hello%20world&case=${case_id}-space-query" \
    "Location" \
    "/location-target?search=hello world&case=${case_id}-space-query" \
    201
run_referenced_invalidation_case \
    space-query-absolute-post \
    POST \
    "/create-abs-space-location?case=${case_id}-space-absolute" \
    "/location-target?search=hello%20world&case=${case_id}-space-absolute" \
    "Location" \
    "http://localhost:8091/location-target?search=hello world&case=${case_id}-space-absolute" \
    201
run_referenced_invalidation_case \
    content-loc-space-path-put \
    PUT \
    "/create-content-location-space?case=${case_id}-space-path" \
    "/content-location-target/${case_id}-space-path%20Doc%201" \
    "Content-Location" \
    "/content-location-target/${case_id}-space-path Doc 1" \
    200

echo "Testing horizontal tabs in Location and Content-Location references..."
run_referenced_invalidation_case \
    tab-query-location-post \
    POST \
    "/create-tab-location?case=${case_id}-tab-query" \
    "/location-target?tab=1%092&case=${case_id}-tab-query" \
    "Location" \
    "/location-target?tab=1${tab}2&case=${case_id}-tab-query" \
    201
run_referenced_invalidation_case \
    content-loc-tab-path-put \
    PUT \
    "/create-content-location-tab?case=${case_id}-tab-path" \
    "/content-location-target/${case_id}-tab-path%09data" \
    "Content-Location" \
    "/content-location-target/${case_id}-tab-path${tab}data" \
    200

echo "Testing comma-space in Location and Content-Location references..."
run_referenced_invalidation_case \
    comma-space-relative-location-post \
    POST \
    "/create-comma-space-location?case=${case_id}-comma-space-rel" \
    "/location-target?q=New%20York,%20NY&case=${case_id}-comma-space-rel" \
    "Location" \
    "/location-target?q=New York, NY&case=${case_id}-comma-space-rel" \
    201
run_referenced_invalidation_case \
    comma-space-abs-location-post \
    POST \
    "/create-abs-comma-space-location?case=${case_id}-comma-space-abs" \
    "/location-target?q=New%20York,%20NY&case=${case_id}-comma-space-abs" \
    "Location" \
    "http://localhost:8091/location-target?q=New York, NY&case=${case_id}-comma-space-abs" \
    201
run_referenced_invalidation_case \
    comma-space-relative-content-location-put \
    PUT \
    "/create-comma-space-content-location?case=${case_id}-comma-space-cl-rel" \
    "/content-location-target?q=foo,%20bar&case=${case_id}-comma-space-cl-rel" \
    "Content-Location" \
    "/content-location-target?q=foo, bar&case=${case_id}-comma-space-cl-rel" \
    200
run_referenced_invalidation_case \
    comma-space-abs-content-location-put \
    PUT \
    "/create-abs-comma-space-content-location?case=${case_id}-comma-space-cl-abs" \
    "/content-location-target?q=foo,%20bar&case=${case_id}-comma-space-cl-abs" \
    "Content-Location" \
    "http://localhost:8091/content-location-target?q=foo, bar&case=${case_id}-comma-space-cl-abs" \
    200
run_referenced_invalidation_case \
    comma-space-path-location-delete \
    DELETE \
    "/create-comma-space-location-path?case=${case_id}-comma-space-path" \
    "/content-location-target/${case_id}-comma-space-path%20New%20York,%20NY" \
    "Location" \
    "/content-location-target/${case_id}-comma-space-path New York, NY" \
    201

echo "Testing comma and already-encoded controls for referenced-URI invalidation..."
run_referenced_invalidation_case \
    comma-no-space-location-post \
    POST \
    "/create-comma-location?case=${case_id}-comma-no-space" \
    "/location-target?q=foo,bar&case=${case_id}-comma-no-space" \
    "Location" \
    "/location-target?q=foo,bar&case=${case_id}-comma-no-space" \
    201
run_referenced_invalidation_case \
    encoded-comma-space-location-post \
    POST \
    "/create-encoded-comma-space-location?case=${case_id}-encoded-comma-space" \
    "/location-target?q=New%20York,%20NY&case=${case_id}-encoded-comma-space" \
    "Location" \
    "/location-target?q=New%20York,%20NY&case=${case_id}-encoded-comma-space" \
    201

echo "Testing comma-space followed by slash or scheme inside one reference..."
run_referenced_invalidation_case \
    comma-slash-location-post \
    POST \
    "/create-comma-slash-location?case=${case_id}-comma-slash" \
    "/location-target?q=a,%20/b&case=${case_id}-comma-slash" \
    "Location" \
    "/location-target?q=a, /b&case=${case_id}-comma-slash" \
    201
run_referenced_invalidation_case \
    comma-scheme-location-post \
    POST \
    "/create-comma-scheme-location?case=${case_id}-comma-scheme" \
    "/location-target?q=a,%20http://example.com/x&case=${case_id}-comma-scheme" \
    "Location" \
    "http://localhost:8091/location-target?q=a, http://example.com/x&case=${case_id}-comma-scheme" \
    201
run_referenced_invalidation_case \
    comma-slash-content-location-put \
    PUT \
    "/create-comma-slash-content-location?case=${case_id}-comma-slash-cl" \
    "/content-location-target?q=a,%20/b&case=${case_id}-comma-slash-cl" \
    "Content-Location" \
    "/content-location-target?q=a, /b&case=${case_id}-comma-slash-cl" \
    200
run_referenced_invalidation_case \
    comma-scheme-content-location-put \
    PUT \
    "/create-comma-scheme-content-location?case=${case_id}-comma-scheme-cl" \
    "/content-location-target?q=a,%20http://example.com/x&case=${case_id}-comma-scheme-cl" \
    "Content-Location" \
    "http://localhost:8091/content-location-target?q=a, http://example.com/x&case=${case_id}-comma-scheme-cl" \
    200

echo "Testing cross-host comma-space Location does not invalidate same-host cache..."
cross_comma_target="/location-target?q=New%20York,%20NY&case=${case_id}-cross-comma-space"
http_request cross-comma-first "${base_url}${cross_comma_target}"
assert_http_status cross-comma-first 200 "first GET of cross-host comma-space target"
assert_cache_state cross-comma-first MISS "first GET of cross-host comma-space target"
cross_comma_id="$(assert_origin_request_id_present cross-comma-first "first GET of cross-host comma-space target")"
http_request cross-comma-second "${base_url}${cross_comma_target}"
assert_cache_state cross-comma-second HIT "second GET of cross-host comma-space target"
assert_same_origin_request_id cross-comma-second "$cross_comma_id" "second GET of cross-host comma-space target"
http_request cross-comma-mutation "${base_url}/create-cross-host-comma-space?case=${case_id}-cross-comma-space" -X POST
assert_http_status cross-comma-mutation 201 "cross-host comma-space POST mutation"
assert_header_contains \
    cross-comma-mutation \
    Location \
    "http://other.example.test:9999/location-target?q=New York, NY&case=${case_id}-cross-comma-space" \
    "cross-host comma-space POST mutation"
http_request cross-comma-after "${base_url}${cross_comma_target}"
assert_cache_state cross-comma-after HIT "GET cross-host comma-space target after cross-host POST"
assert_same_origin_request_id cross-comma-after "$cross_comma_id" "GET cross-host comma-space target after cross-host POST"
echo "OK: cross-host comma-space Location did not invalidate the same-host cached object"

# curl on some hosts rejects a response with multiple Location headers
# ("Multiple Location headers", curl error 8), so send the two-field
# mutation with python3 http.client, which preserves duplicate headers
# and writes the same response files as http_request (curl -D/-o).
http_post_via_python() {
    local name="$1"
    local url="$2"
    python3 - "$url" "$(response_headers_path "$name")" "$(response_body_path "$name")" <<'PYEOF'
import http.client
import sys
from urllib.parse import urlsplit

url, headers_path, body_path = sys.argv[1:4]
target = urlsplit(url)
path = target.path or "/"
if target.query:
    path += "?" + target.query
connection = http.client.HTTPConnection(target.hostname, target.port, timeout=10)
connection.request("POST", path)
response = connection.getresponse()
with open(headers_path, "w", encoding="utf-8") as headers_file:
    headers_file.write(f"HTTP/1.1 {response.status} {response.reason}" + chr(13) + chr(10))
    for header, value in response.getheaders():
        headers_file.write(f"{header}: {value}" + chr(13) + chr(10))
    headers_file.write(chr(13) + chr(10))
with open(body_path, "wb") as body_file:
    body_file.write(response.read())
connection.close()
PYEOF
}

echo "Testing true two-field Location does not invalidate unrelated or joined-literal URLs..."
# Varnish exposes the first Location field via beresp.http.Location (verified
# by probe in the run log); the first named URI is therefore invalidated,
# while the second named, unrelated, and joined-literal URLs are not. This
# proves the comma-space handling never bans a URL the origin did not name.
two_one_target="/location-target?case=${case_id}-two-one"
two_two_target="/location-target?case=${case_id}-two-two"
two_unrelated_target="/location-target?case=${case_id}-two-unrelated"
two_joined_target="/location-target?case=${case_id}-two-one,%20/location-target?case=${case_id}-two-two"
http_request two-one-first "${base_url}${two_one_target}"
two_one_id="$(assert_origin_request_id_present two-one-first 'two-field first named target')"
http_request two-one-second "${base_url}${two_one_target}"
assert_cache_state two-one-second HIT 'second GET of two-field first named target'
http_request two-two-first "${base_url}${two_two_target}"
two_two_id="$(assert_origin_request_id_present two-two-first 'two-field second named target')"
http_request two-two-second "${base_url}${two_two_target}"
assert_cache_state two-two-second HIT 'second GET of two-field second named target'
http_request two-unrelated-first "${base_url}${two_unrelated_target}"
two_unrelated_id="$(assert_origin_request_id_present two-unrelated-first 'two-field unrelated target')"
http_request two-unrelated-second "${base_url}${two_unrelated_target}"
assert_cache_state two-unrelated-second HIT 'second GET of two-field unrelated target'
http_request two-joined-first "${base_url}${two_joined_target}"
two_joined_id="$(assert_origin_request_id_present two-joined-first 'two-field joined-literal target')"
http_request two-joined-second "${base_url}${two_joined_target}"
assert_cache_state two-joined-second HIT 'second GET of two-field joined-literal target'
http_post_via_python two-field-mutation "${base_url}/create-two-location?case=${case_id}-two"
assert_http_status two-field-mutation 201 'POST two-field Location mutation'
if [ "$(grep -i -c '^Location:' "$(response_headers_path two-field-mutation)")" -ne 2 ]; then
    echo "FAIL: expected two Location fields on two-field mutation response" >&2
    dump_response two-field-mutation
    exit 1
fi
http_request two-one-after "${base_url}${two_one_target}"
assert_cache_state two-one-after MISS 'two-field first named target after POST'
assert_different_origin_request_id two-one-after "$two_one_id" 'two-field first named target after POST'
http_request two-two-after "${base_url}${two_two_target}"
assert_cache_state two-two-after HIT 'two-field second named target after POST'
assert_same_origin_request_id two-two-after "$two_two_id" 'two-field second named target after POST'
http_request two-unrelated-after "${base_url}${two_unrelated_target}"
assert_cache_state two-unrelated-after HIT 'two-field unrelated target after POST'
assert_same_origin_request_id two-unrelated-after "$two_unrelated_id" 'two-field unrelated target after POST'
http_request two-joined-after "${base_url}${two_joined_target}"
assert_cache_state two-joined-after HIT 'two-field joined-literal target after POST'
assert_same_origin_request_id two-joined-after "$two_joined_id" 'two-field joined-literal target after POST'
echo "OK: true two-field Location invalidated only the first named URL, not unrelated or joined-literal URLs"

echo "Testing absolute empty-path query Location and Content-Location invalidation..."
run_empty_path_query_invalidation_case \
    abs-query-post \
    POST \
    "/create-abs-query" \
    "Location" \
    201
run_empty_path_query_invalidation_case \
    content-loc-abs-query-put \
    PUT \
    "/create-content-location-abs-query" \
    "Content-Location" \
    200

echo "Testing absolute authority-only Location invalidation..."
run_referenced_invalidation_case \
    authority-only-post \
    POST \
    "/create-authority-only?case=${case_id}-authority-only" \
    "/" \
    "Location" \
    "http://localhost:8091" \
    201

echo "Testing relative Location invalidation for every unsafe method..."
for method in POST PUT DELETE PATCH; do
    method_slug="$(printf '%s' "$method" | tr '[:upper:]' '[:lower:]')"
    run_referenced_invalidation_case \
        "rel-${method_slug}" \
        "$method" \
        "/create-rel?case=${case_id}-${method_slug}" \
        "/location-target?case=${case_id}-${method_slug}" \
        "Location" \
        "/location-target?case=${case_id}-${method_slug}" \
        201
done

echo "Testing absolute Location invalidation on POST..."
run_referenced_invalidation_case \
    abs-post \
    POST \
    "/create-abs?case=${case_id}-abs" \
    "/location-target?case=${case_id}-abs" \
    "Location" \
    "http://localhost:8091/location-target?case=${case_id}-abs" \
    201

echo "Testing network-path default-port normalization..."
for header in Location Content-Location; do
    prefix="network-default-${header}"
    target="/dir/item?case=${case_id}-${header}"
    http_request "${prefix}-first" "${base_url}${target}" -H 'Host: localhost'
    first_id="$(assert_origin_request_id_present "${prefix}-first" 'network default-port target')"
    http_request "${prefix}-second" "${base_url}${target}" -H 'Host: localhost'
    assert_cache_state "${prefix}-second" HIT 'primed network default-port target'
    ref="//LOCALHOST:080${target}"
    encoded_ref="$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$ref")"
    http_request "${prefix}-mutation" "${base_url}/dir/mutate?header=${header}&ref=${encoded_ref}" -X POST -H 'Host: localhost'
    assert_http_status "${prefix}-mutation" 201 'network default-port mutation'
    assert_header_contains "${prefix}-mutation" "$header" "$ref" 'network default-port mutation'
    http_request "${prefix}-after" "${base_url}${target}" -H 'Host: localhost'
    assert_cache_state "${prefix}-after" MISS 'network default-port target after mutation'
    assert_different_origin_request_id "${prefix}-after" "$first_id" 'network default-port target after mutation'
done

echo "Testing default-port variant Location invalidation..."
run_variant_port_invalidation_case \
    variant-leading-zero \
    create-abs-default-port \
    "localhost:080" \
    http \
    variant-leading-zero
run_variant_port_invalidation_case \
    variant-empty \
    create-abs-empty-port \
    "localhost:" \
    http \
    variant-empty
run_variant_port_invalidation_case \
    variant-https-leading-zero \
    create-https-default-port \
    "localhost:0443" \
    https \
    variant-https-leading-zero

echo "Testing Content-Location invalidation on PUT..."
run_referenced_invalidation_case \
    content-loc-put \
    PUT \
    "/create-content-location?case=${case_id}-cl" \
    "/content-location-target?case=${case_id}-cl" \
    "Content-Location" \
    "/content-location-target?case=${case_id}-cl" \
    200

echo "Testing cross-host Location does not invalidate same-host cache..."
cross_target="/location-target?case=${case_id}-cross"
http_request cross-first "${base_url}${cross_target}"
assert_http_status cross-first 200 "first GET of cross-host target"
assert_cache_state cross-first MISS "first GET of cross-host target"
cross_id="$(assert_origin_request_id_present cross-first "first GET of cross-host target")"

http_request cross-second "${base_url}${cross_target}"
assert_cache_state cross-second HIT "second GET of cross-host target"
assert_same_origin_request_id cross-second "$cross_id" "second GET of cross-host target"

http_request cross-mutation "${base_url}/create-cross-host?case=${case_id}-cross" -X POST
assert_http_status cross-mutation 201 "cross-host POST mutation"
assert_header_contains \
    cross-mutation \
    Location \
    "http://other.example.test:9999/location-target?case=${case_id}-cross" \
    "cross-host POST mutation"

http_request cross-after "${base_url}${cross_target}"
assert_cache_state cross-after HIT "GET cross-host target after cross-host POST"
assert_same_origin_request_id cross-after "$cross_id" "GET cross-host target after cross-host POST"
echo "OK: cross-host Location did not invalidate the same-host cached object"

echo "Testing mixed-case Location host invalidation for every unsafe method..."
for method in POST PUT DELETE PATCH; do
    method_slug="$(printf '%s' "$method" | tr '[:upper:]' '[:lower:]')"
    run_referenced_invalidation_case \
        "mixed-${method_slug}" \
        "$method" \
        "/create-abs-mixed-host?case=${case_id}-mixed-${method_slug}" \
        "/location-target?case=${case_id}-mixed-${method_slug}" \
        "Location" \
        "http://LocalHost:8091/location-target?case=${case_id}-mixed-${method_slug}" \
        201
done

echo "Testing uppercase Location host invalidation on POST..."
run_referenced_invalidation_case \
    upper-post \
    POST \
    "/create-abs-upper-host?case=${case_id}-upper" \
    "/location-target?case=${case_id}-upper" \
    "Location" \
    "http://LOCALHOST:8091/location-target?case=${case_id}-upper" \
    201

echo "Testing uppercase Content-Location host invalidation on PUT..."
run_referenced_invalidation_case \
    content-loc-upper-put \
    PUT \
    "/create-content-location-abs-upper-host?case=${case_id}-cl-upper" \
    "/content-location-target?case=${case_id}-cl-upper" \
    "Content-Location" \
    "http://LOCALHOST:8091/content-location-target?case=${case_id}-cl-upper" \
    200

echo "Testing mixed-case Content-Location host invalidation on PUT..."
run_referenced_invalidation_case \
    content-loc-mixed-put \
    PUT \
    "/create-content-location-abs-mixed?case=${case_id}-cl-mixed" \
    "/content-location-target?case=${case_id}-cl-mixed" \
    "Content-Location" \
    "http://LocalHost:8091/content-location-target?case=${case_id}-cl-mixed" \
    200

echo "Testing mixed-case cross-host Location does not invalidate same-host cache..."
cross_mixed_target="/location-target?case=${case_id}-cross-mixed"
http_request cross-mixed-first "${base_url}${cross_mixed_target}"
assert_http_status cross-mixed-first 200 "first GET of mixed-case cross-host target"
assert_cache_state cross-mixed-first MISS "first GET of mixed-case cross-host target"
cross_mixed_id="$(assert_origin_request_id_present cross-mixed-first "first GET of mixed-case cross-host target")"

http_request cross-mixed-second "${base_url}${cross_mixed_target}"
assert_cache_state cross-mixed-second HIT "second GET of mixed-case cross-host target"
assert_same_origin_request_id cross-mixed-second "$cross_mixed_id" "second GET of mixed-case cross-host target"

http_request cross-mixed-mutation "${base_url}/create-cross-host-mixed?case=${case_id}-cross-mixed" -X POST
assert_http_status cross-mixed-mutation 201 "mixed-case cross-host POST mutation"
assert_header_contains \
    cross-mixed-mutation \
    Location \
    "http://Other.Example.Test:9999/location-target?case=${case_id}-cross-mixed" \
    "mixed-case cross-host POST mutation"

http_request cross-mixed-after "${base_url}${cross_mixed_target}"
assert_cache_state cross-mixed-after HIT "GET mixed-case cross-host target after mixed-case cross-host POST"
assert_same_origin_request_id cross-mixed-after "$cross_mixed_id" "GET mixed-case cross-host target after mixed-case cross-host POST"
echo "OK: mixed-case cross-host Location did not invalidate the same-host cached object"

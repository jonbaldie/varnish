#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=test/e2e/http-cache-assert.sh
source "$repo_root/test/e2e/http-cache-assert.sh"

base_url="http://127.0.0.1:8081"
case_id="forwarded-$RANDOM-$RANDOM"

host_path="/forwarded-host?case=${case_id}"
http_request forwarded-host-attack "${base_url}${host_path}" \
    -H 'Host: victim.example' \
    -H 'X-Forwarded-Host: attacker.example'
assert_http_status forwarded-host-attack 200 'attacker forwarded-host response'
assert_cache_state forwarded-host-attack MISS 'attacker forwarded-host variant'
assert_body_field_equals forwarded-host-attack forwarded_host attacker.example \
    'attacker forwarded-host variant'
host_attack_id="$(assert_origin_request_id_present forwarded-host-attack \
    'attacker forwarded-host variant')"

http_request forwarded-host-victim "${base_url}${host_path}" \
    -H 'Host: victim.example'
assert_http_status forwarded-host-victim 200 'normal victim forwarded-host response'
assert_cache_state forwarded-host-victim MISS 'normal victim forwarded-host variant'
assert_body_field_equals forwarded-host-victim forwarded_host victim.example \
    'normal victim forwarded-host variant'
assert_different_origin_request_id forwarded-host-victim "$host_attack_id" \
    'normal victim forwarded-host variant'
host_victim_id="$(assert_origin_request_id_present forwarded-host-victim \
    'normal victim forwarded-host variant')"

http_request forwarded-host-victim-repeat "${base_url}${host_path}" \
    -H 'Host: victim.example'
assert_cache_state forwarded-host-victim-repeat HIT \
    'repeated normal forwarded-host variant'
assert_same_origin_request_id forwarded-host-victim-repeat "$host_victim_id" \
    'repeated normal forwarded-host variant'

proto_path="/forwarded-proto?case=${case_id}"
http_request forwarded-proto-attack "${base_url}${proto_path}" \
    -H 'Host: victim.example' \
    -H 'X-Forwarded-Proto: http'
assert_http_status forwarded-proto-attack 301 'attacker forwarded-proto redirect'
assert_cache_state forwarded-proto-attack MISS 'attacker forwarded-proto variant'
assert_header_contains forwarded-proto-attack Location \
    "https://victim.example${proto_path}" 'attacker forwarded-proto redirect'
proto_attack_id="$(assert_origin_request_id_present forwarded-proto-attack \
    'attacker forwarded-proto variant')"

http_request forwarded-proto-victim "${base_url}${proto_path}" \
    -H 'Host: victim.example' \
    -H 'X-Forwarded-Proto: https'
assert_http_status forwarded-proto-victim 200 'HTTPS victim forwarded-proto response'
assert_cache_state forwarded-proto-victim MISS 'HTTPS victim forwarded-proto variant'
assert_body_field_equals forwarded-proto-victim forwarded_proto https \
    'HTTPS victim forwarded-proto variant'
assert_different_origin_request_id forwarded-proto-victim "$proto_attack_id" \
    'HTTPS victim forwarded-proto variant'
proto_victim_id="$(assert_origin_request_id_present forwarded-proto-victim \
    'HTTPS victim forwarded-proto variant')"

http_request forwarded-proto-victim-repeat "${base_url}${proto_path}" \
    -H 'Host: victim.example' \
    -H 'X-Forwarded-Proto: https'
assert_cache_state forwarded-proto-victim-repeat HIT \
    'repeated HTTPS forwarded-proto variant'
assert_same_origin_request_id forwarded-proto-victim-repeat "$proto_victim_id" \
    'repeated HTTPS forwarded-proto variant'

echo "OK: hostile forwarded-host/proto objects cannot poison normal cache variants"

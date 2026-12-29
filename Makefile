SHELL := /bin/bash

.PHONY: test-hostile-locks build test test-makefile-shell test-restart-docs test-run-docker-gates test-hitl-run-selection test-restart-environment test-existence test-vcl-compile test-smoke test-container-restart test-smoke-runtime-interface test-backend-config-adapter test-integration test-host-header test-host-header-invalid test-security test-purge test-grace test-perf test-e2e-hard test-e2e-harness-module test-e2e-scenario-config test-compose-fixture-lifecycle test-hostile-forwarded-headers test-hostile-static-cookie test-hostile-static-cookie-canary test-hostile-account-cookie-isolation test-hostile-set-cookie-isolation test-hostile-query-suffix test-hostile-query-suffix-canary test-hostile-accept-encoding test-hostile-accept-encoding-canary test-hostile-deflate-encoding test-hostile-deflate-encoding-canary test-5xx-not-cached test-purge-unauthorized test-post-not-cached test-hostile-post-canary test-grace-stale test-hostile-vary-star test-hostile-vary-star-canary test-hostile-authorization test-hostile-authorization-canary test-hostile-zero-ttl test-hostile-zero-ttl-canary test-hostile-invalid-expires-canary test-hostile-nonstatic-invalid-expires-canary test-hostile-surrogate-esi test-hostile-surrogate-esi-canary test-hostile-revalidate test-hostile-revalidate-canary test-hostile-unsafe-location test-compose-image-rebuild test-campaign test-campaign-runtime-health test-campaign-report test-varnish-version test-safe

IMAGE := jonbaldie/varnish:latest
CONTAINER_PREFIX := varnish-test

build:
	set -euo pipefail; \
	docker build --pull -t $(IMAGE) .

# test-makefile-shell: Validates the shell environment supports required features
# This is a canary test that catches shell compatibility issues early, before they
# manifest as cryptic failures in other tests. It verifies that:
# - The shell supports 'set -euo pipefail' (bash-specific feature)
# - The environment is properly configured for running the test suite
# Run this first if you suspect shell configuration issues.
test-makefile-shell:
	@echo "=== Test: Makefile shell compatibility ==="
	@set -euo pipefail; echo "OK: pipefail supported"
	@echo "=== Test: Makefile shell compatibility PASSED ==="

test: build test-varnish-version test-restart-docs test-run-docker-gates test-hitl-run-selection test-existence test-vcl-compile test-smoke test-container-restart test-smoke-runtime-interface test-backend-config-adapter test-campaign-runtime-health test-campaign-report test-campaign-origin-observation test-e2e-harness-module test-compose-fixture-lifecycle test-integration test-host-header test-host-header-invalid test-security test-purge test-grace

.PHONY: test-dev
test-dev: test-makefile-shell test-restart-docs test-run-docker-gates test-hitl-run-selection test-e2e-harness-module
	/start.sh --check
	python3 test/campaign/assert_http_client.py
	python3 test/campaign/assert_origin_observation.py --varnish

test-restart-docs:
	@echo "=== Test: Restart documentation ==="
	@python3 ./test/e2e/assert-restart-docs.py
	@echo "=== Test: Restart documentation PASSED ==="

test-run-docker-gates:
	@echo "=== Test: Safe Docker gate runner exit propagation ==="
	@bash ./test/e2e/assert-run-docker-gates.sh
	@echo "=== Test: Safe Docker gate runner exit propagation PASSED ==="

test-hitl-run-selection:
	@echo "=== Test: HITL latest failed master run selection ==="
	@bash ./test/e2e/assert-hitl-run-selection.sh
	@echo "=== Test: HITL latest failed master run selection PASSED ==="

test-restart-environment:
	@echo "=== Test: Restart and backend environment lifecycle ==="
	@python3 ./test/e2e/assert-restart-environment.py
	@echo "=== Test: Restart and backend environment lifecycle PASSED ==="

test-e2e-hard: test-grace-5xx test-e2e-harness-module test-e2e-scenario-config test-hostile-locks test-hostile-forwarded-headers test-hostile-static-cookie test-hostile-static-cookie-canary test-hostile-account-cookie-isolation test-hostile-set-cookie-isolation test-hostile-query-suffix test-hostile-query-suffix-canary test-hostile-accept-encoding test-hostile-accept-encoding-canary test-hostile-deflate-encoding test-hostile-deflate-encoding-canary test-5xx-not-cached test-purge-unauthorized test-post-not-cached test-hostile-post-canary test-grace-stale test-hostile-vary-star test-hostile-vary-star-canary test-hostile-authorization test-hostile-authorization-canary test-hostile-zero-ttl test-hostile-zero-ttl-canary test-hostile-invalid-expires-canary test-hostile-nonstatic-invalid-expires-canary test-hostile-surrogate-esi test-hostile-surrogate-esi-canary test-hostile-revalidate test-hostile-revalidate-canary test-hostile-unsafe-location test-hostile-unsafe-location-canary test-compose-image-rebuild test-restart-environment

test-hostile-locks:
	@echo "=== Test: Hostile scenario lock ownership ==="
	@python3 ./test/e2e/test-hostile-locks.py

test-compose-image-rebuild:
	@echo "=== Test: Compose image VCL rebuild and mounted cache policy ==="
	@python3 ./test/e2e/assert-compose-image-rebuild.py

test-safe:
	@bash ./scripts/run-docker-gates.sh

test-varnish-version:
	@echo "=== Test: Varnish package versions (DSA-6584-1) ==="
	@bash ./test/e2e/assert-varnish-version.sh $(IMAGE)
	@echo "=== Test: Varnish package versions PASSED ==="

test-existence:
	@echo "=== Test: File existence ==="
	@set -euo pipefail; \
	cid=$$(docker create --cpus 1 --memory 512m --pids-limit 100 $(IMAGE)); \
	tmpdir=$$(mktemp -d); \
	trap "docker rm -f $$cid >/dev/null 2>&1; rm -rf $$tmpdir" EXIT; \
	for f in /usr/sbin/varnishd /etc/varnish/default.vcl /etc/varnish/backend.vcl /etc/varnish/cache-policy.vcl /start.sh; do \
		if ! docker cp $$cid:$$f $$tmpdir/ >/dev/null 2>&1; then \
			echo "FAIL: $$f not found"; \
			exit 1; \
		fi; \
		echo "OK: $$f exists"; \
	done; \
	echo "=== Test: File existence PASSED ==="

test-vcl-compile:
	@echo "=== Test: VCL compilation ==="
	@set -euo pipefail; \
	name="$(CONTAINER_PREFIX)-emb-$$(openssl rand -hex 4)"; \
	docker run --rm --name $$name --cpus 1 --memory 512m --pids-limit 100 $(IMAGE) /start.sh --check >/dev/null; \
	echo "OK: Embedded VCL compiles"; \
	name="$(CONTAINER_PREFIX)-emb-config-$$(openssl rand -hex 4)"; \
	docker run --rm --name $$name --cpus 1 --memory 512m --pids-limit 100 \
		-e VARNISH_BACKEND_HOST=localhost \
		-e VARNISH_BACKEND_PORT=9090 \
		-e VARNISH_BACKEND_PROBE_PATH=/healthz \
		$(IMAGE) /start.sh --check; \
	echo "OK: Embedded VCL compiles with configured backend output"; \
	name="$(CONTAINER_PREFIX)-compose-config-$$(openssl rand -hex 4)"; \
	docker run --rm --name $$name --cpus 1 --memory 512m --pids-limit 100 --add-host web:127.0.0.1 \
		-e VARNISH_BACKEND_HOST=web -e VARNISH_BACKEND_PORT=80 -e VARNISH_BACKEND_PROBE_PATH=/ \
		$(IMAGE) /start.sh --check >/dev/null; \
	echo "OK: Compose backend adapter VCL compiles"; \
	name="$(CONTAINER_PREFIX)-hostile-config-$$(openssl rand -hex 4)"; \
	docker run --rm --name $$name --cpus 1 --memory 512m --pids-limit 100 --add-host hostile-backend:127.0.0.1 \
		-e VARNISH_BACKEND_HOST=hostile-backend -e VARNISH_BACKEND_PORT=8080 -e VARNISH_BACKEND_PROBE_PATH=/ready \
		$(IMAGE) /start.sh --check >/dev/null; \
	echo "OK: Hostile backend adapter VCL compiles"; \
	name="$(CONTAINER_PREFIX)-repo-$$(openssl rand -hex 4)"; \
	docker run --rm --name $$name --cpus 1 --memory 512m --pids-limit 100 --add-host web:127.0.0.1 -v $$(pwd)/default.vcl:/etc/varnish/default.vcl:ro -v $$(pwd)/cache-policy.vcl:/etc/varnish/cache-policy.vcl:ro $(IMAGE) /start.sh --check >/dev/null; \
	echo "OK: Repo VCL compiles"; \
	echo "=== Test: VCL compilation PASSED ==="
test-smoke:
	@echo "=== Test: Smoke test ==="
	@set -euo pipefail; \
		name="$(CONTAINER_PREFIX)-smoke-$$(openssl rand -hex 4)"; \
		host_port=18080; \
		docker run -d --name $$name --cpus 1 --memory 2g --pids-limit 512 -p 127.0.0.1:$$host_port:80 $(IMAGE) >/dev/null; \
		trap "docker rm -f $$name >/dev/null 2>&1" EXIT; \
		echo "Waiting for varnishd to serve HTTP on $$host_port..."; \
		timeout=30; \
		status="000"; \
		while [ $$timeout -gt 0 ]; do \
			status=$$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 http://localhost:$$host_port || true); \
			if [ "$$status" != "000" ]; then \
				echo "OK: varnishd served HTTP $$status on port $$host_port"; \
				break; \
			fi; \
			sleep 1; \
			timeout=$$((timeout - 1)); \
		done; \
		if [ "$$status" = "000" ]; then \
			echo "FAIL: varnishd did not serve HTTP within 30s"; \
			docker logs $$name; \
			exit 1; \
		fi; \
		docker exec $$name varnishadm status >/dev/null; \
		echo "OK: varnishadm status responded"; \
		echo "=== Test: Smoke test PASSED ==="

test-container-restart:
	@echo "=== Test: Container restart ==="
	@set -euo pipefail; \
		name="$(CONTAINER_PREFIX)-restart-$$(openssl rand -hex 4)"; \
		host_port=18083; \
		docker run -d --name $$name --cpus 1 --memory 2g --pids-limit 512 -p 127.0.0.1:$$host_port:80 $(IMAGE) >/dev/null; \
		trap "docker rm -f $$name >/dev/null 2>&1" EXIT; \
		for phase in initial restarted; do \
			if [ "$$phase" = "restarted" ]; then \
				docker restart $$name >/dev/null; \
			fi; \
			echo "Waiting for $$phase varnishd HTTP on $$host_port..."; \
			timeout=30; \
			status="000"; \
			while [ $$timeout -gt 0 ]; do \
				status=$$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 http://localhost:$$host_port || true); \
				if [ "$$status" != "000" ]; then \
					echo "OK: $$phase container served HTTP $$status"; \
					break; \
				fi; \
				sleep 1; \
				timeout=$$((timeout - 1)); \
			done; \
			if [ "$$status" = "000" ]; then \
				echo "FAIL: $$phase container did not expose HTTP on $$host_port"; \
				docker logs $$name; \
				exit 1; \
			fi; \
		done; \
		echo "=== Test: Container restart PASSED ==="

test-smoke-runtime-interface:
	@echo "=== Test: Runtime start interface ==="
	@bash ./test/e2e/assert-check-isolation.sh $(IMAGE)
	@bash ./test/e2e/assert-config-check.sh $(IMAGE)
	@set -euo pipefail; \
	name="$(CONTAINER_PREFIX)-runtime-$$(openssl rand -hex 4)"; \
	host_port=18081; \
		tmpdir=$$(mktemp -d); \
		trap "docker rm -f $$name >/dev/null 2>&1; rm -rf $$tmpdir" EXIT; \
		docker run -d --name $$name --cpus 1 --memory 2g --pids-limit 512 \
			-e VARNISH_LISTEN=0.0.0.0:8080 \
			-p 127.0.0.1:$$host_port:8080 \
			$(IMAGE) >/dev/null; \
		echo "Waiting for overridden HTTP listener on $$host_port..."; \
		timeout=30; \
		status="000"; \
		while [ $$timeout -gt 0 ]; do \
			status=$$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 http://localhost:$$host_port || true); \
			if [ "$$status" != "000" ]; then \
				echo "OK: runtime override served HTTP $$status on port $$host_port"; \
				break; \
			fi; \
			sleep 1; \
			timeout=$$((timeout - 1)); \
		done; \
		if [ "$$status" = "000" ]; then \
			echo "FAIL: runtime override did not expose HTTP on port $$host_port"; \
			docker logs $$name; \
			exit 1; \
		fi; \
		docker rm -f $$name >/dev/null; \
		for binary in varnishd /usr/sbin/varnishd; do \
			override_name="$(CONTAINER_PREFIX)-start-override-$$(openssl rand -hex 4)"; \
			trap 'docker rm -f "$$override_name" >/dev/null 2>&1 || true; rm -rf "$$tmpdir"' EXIT; \
			if [ "$$binary" = "varnishd" ]; then override_port=18084; else override_port=18085; fi; \
			docker run -d --name $$override_name --cpus 1 --memory 2g --pids-limit 512 -p 127.0.0.1:$$override_port:8080 \
				-e "VARNISH_START=$$binary -F -f /etc/varnish/default.vcl -a 0.0.0.0:8080 -s malloc,64m" \
				$(IMAGE) >/dev/null; \
			echo "Waiting for VARNISH_START '$$binary' command on $$override_port..."; \
			timeout=30; \
			status="000"; \
			while [ $$timeout -gt 0 ]; do \
				status=$$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 http://127.0.0.1:$$override_port || true); \
				if [ "$$status" != "000" ]; then \
					echo "OK: VARNISH_START '$$binary' served HTTP $$status"; \
					break; \
				fi; \
				if [ "$$(docker inspect -f '{{.State.Running}}' $$override_name)" != "true" ]; then \
					echo "FAIL: VARNISH_START '$$binary' container exited before serving HTTP"; \
					docker logs $$override_name; \
					exit 1; \
				fi; \
				sleep 1; \
				timeout=$$((timeout - 1)); \
			done; \
			if [ "$$status" = "000" ]; then \
				echo "FAIL: VARNISH_START '$$binary' did not expose HTTP"; \
				docker logs $$override_name; \
				exit 1; \
			fi; \
			docker exec $$override_name varnishadm status >/dev/null; \
			docker rm -f $$override_name >/dev/null; \
		done; \
		echo "OK: VARNISH_START works on the stock image without clearing defaults"; \
		assert_fails_fast() { \
			local var_name="$$1"; \
			local var_val="$$2"; \
			local expected_msg="$$3"; \
			local log="$$tmpdir/$$(echo "$$var_name-$$var_val" | tr -c 'a-zA-Z0-9' '_').log"; \
			set +e; \
			docker run --rm --cpus 1 --memory 512m --pids-limit 100 -e "$$var_name=$$var_val" $(IMAGE) >"$$log" 2>&1 & \
			local pid=$$!; \
			for _ in 1 2 3 4 5; do \
				if ! kill -0 $$pid >/dev/null 2>&1; then \
					break; \
				fi; \
				sleep 1; \
			done; \
			if kill -0 $$pid >/dev/null 2>&1; then \
				kill $$pid >/dev/null 2>&1 || true; \
				wait $$pid >/dev/null 2>&1 || true; \
				echo "FAIL: $$var_name='$$var_val' should fail fast"; \
				cat "$$log"; \
				exit 1; \
			else \
				wait $$pid; \
				local status=$$?; \
				if [ $$status -ne 1 ]; then \
					echo "FAIL: $$var_name='$$var_val' expected exit code 1, got $$status"; \
					cat "$$log"; \
					exit 1; \
				fi; \
			fi; \
			set -e; \
			if ! grep -q "$$expected_msg" "$$log"; then \
				echo "FAIL: $$var_name='$$var_val' expected '$$expected_msg'"; \
				cat "$$log"; \
				exit 1; \
			fi; \
		}; \
		assert_fails_fast "VARNISH_LISTEN" "invalid" "Invalid VARNISH_LISTEN"; \
		assert_fails_fast "VARNISH_LISTEN" "0.0.0.0:0" "Invalid VARNISH_LISTEN '0.0.0.0:0'; expected port between 1 and 65535"; \
		assert_fails_fast "VARNISH_LISTEN" "0.0.0.0:70000" "Invalid VARNISH_LISTEN '0.0.0.0:70000'; expected port between 1 and 65535"; \
		assert_fails_fast "VARNISH_STORAGE" "malloc" "Invalid VARNISH_STORAGE 'malloc'; expected backend,size"; \
		assert_fails_fast "VARNISH_STORAGE" "malloc," "Invalid VARNISH_STORAGE 'malloc,'; expected backend,size"; \
		assert_fails_fast "VARNISH_STORAGE" ",1g" "Invalid VARNISH_STORAGE ',1g'; expected backend,size"; \
		assert_start_conflict() { \
			local setting="$$1"; \
			local output; \
			local status; \
			set +e; \
			output=$$(docker run --rm --cpus 1 --memory 512m --pids-limit 100 -e 'VARNISH_START=echo hi' -e "$$setting" $(IMAGE) 2>&1); \
			status=$$?; \
			set -e; \
			if [ $$status -ne 1 ] || ! printf '%s' "$$output" | grep -Fq "VARNISH_START cannot be combined"; then \
				echo "FAIL: VARNISH_START with $$setting should fail with a clear conflict"; \
				printf '%s\n' "$$output"; \
				exit 1; \
			fi; \
			echo "OK: VARNISH_START conflicts with $$setting"; \
		}; \
		assert_start_conflict "VARNISH_LISTEN=0.0.0.0:80"; \
		assert_start_conflict "VARNISH_VCL=/etc/varnish/default.vcl"; \
		assert_start_conflict "VARNISH_STORAGE=malloc,64m"; \
		assert_start_conflict "VARNISH_EXTRA_ARGS=-p thread_pool_min=1"; \
		assert_start_conflict "VARNISH_BACKEND_HOST=localhost"; \
		assert_start_conflict "VARNISH_BACKEND_PORT=8080"; \
		assert_start_conflict "VARNISH_BACKEND_PROBE_PATH=/healthz"; \
	name="$(CONTAINER_PREFIX)-backend-config-$$(openssl rand -hex 4)"; \
	docker run -d --name $$name --cpus 1 --memory 2g --pids-limit 512 \
		-e VARNISH_BACKEND_HOST=localhost \
		-e VARNISH_BACKEND_PORT=9090 \
		-e VARNISH_BACKEND_PROBE_PATH=/healthz \
		-p 127.0.0.1:18082:80 \
		$(IMAGE) >/dev/null; \
	echo "Waiting for backend-configured container on 18082..."; \
	timeout=30; \
	status="000"; \
	while [ $$timeout -gt 0 ]; do \
		status=$$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 http://localhost:18082 || true); \
		if [ "$$status" != "000" ]; then \
			echo "OK: backend-configured runtime served HTTP $$status"; \
			break; \
		fi; \
		sleep 1; \
		timeout=$$((timeout - 1)); \
	done; \
	if [ "$$status" = "000" ]; then \
		echo "FAIL: backend-configured runtime did not expose HTTP on 18082"; \
		docker logs $$name; \
		docker rm -f $$name >/dev/null 2>&1 || true; \
		exit 1; \
	fi; \
	active_vcl=$$(docker exec $$name varnishadm vcl.show -v boot); \
	grep -q '.host = "localhost";' <<< "$$active_vcl" || { \
		echo "FAIL: expected rendered backend host in backend VCL"; \
		docker exec $$name cat /etc/varnish/backend.vcl; \
		exit 1; \
	}; \
	grep -q '.port = "9090";' <<< "$$active_vcl" || { \
		echo "FAIL: expected rendered backend port in backend VCL"; \
		docker exec $$name cat /etc/varnish/backend.vcl; \
		exit 1; \
	}; \
	grep -q '.url = "/healthz";' <<< "$$active_vcl" || { \
		echo "FAIL: expected rendered backend probe path in backend VCL"; \
		docker exec $$name cat /etc/varnish/backend.vcl; \
		exit 1; \
	}; \
	: 'Check uses an unused listener because varnishd -C also binds sockets'; \
	docker exec -e VARNISH_LISTEN=0.0.0.0:8081 $$name /start.sh --check >/dev/null; \
	docker rm -f $$name >/dev/null; \
	echo "OK: invalid listen configuration failed clearly"; \
	echo "=== Test: Runtime start interface PASSED ==="

test-backend-config-adapter:
	@echo "=== Test: Backend configuration adapter ==="
	@./test/e2e/assert-backend-config-adapter.sh
	@echo "=== Test: Backend configuration adapter PASSED ==="

test-integration:
	@echo "=== Test: Integration test ==="
	@./test/e2e/compose-fixture.sh run --compose-file "$(CURDIR)/docker-compose.yml" --readiness-url http://localhost --ready-message "OK: Services are ready" --timeout 60 -- "$(CURDIR)/test/e2e/assert-compose-integration.sh"
	@echo "=== Test: Integration test PASSED ==="

test-host-header:
	@echo "=== Test: Host header compliance (RFC 9112 / RFC 9110) ==="
	@./test/e2e/compose-fixture.sh run --compose-file "$(CURDIR)/docker-compose.yml" --readiness-url http://localhost --ready-message "OK: Services are ready" --timeout 60 -- "$(CURDIR)/test/e2e/assert-host-header.sh"
	@echo "=== Test: Host header compliance PASSED ==="

test-host-header-invalid:
	@echo "=== Test: Invalid Host header values are rejected (RFC 9112 / RFC 9110) ==="
	@./test/e2e/run-hostile-scenario.sh host-header

test-security:
	@echo "=== Test: Security (non-root user) ==="
	@set -euo pipefail; \
	user=$$(docker run --rm --cpus 1 --memory 512m --pids-limit 100 $(IMAGE) whoami); \
	if [ "$$user" != "varnish" ]; then \
		echo "FAIL: Expected user 'varnish', got '$$user'"; \
		exit 1; \
	fi; \
	echo "OK: Container runs as varnish user"; \
	echo "=== Test: Security PASSED ==="

test-purge:
	@echo "=== Test: PURGE ==="
	@./test/e2e/compose-fixture.sh run --compose-file "$(CURDIR)/docker-compose.yml" --readiness-url http://localhost --ready-message "OK: Services are ready" --timeout 60 -- "$(CURDIR)/test/e2e/assert-compose-purge.sh"
	@echo "=== Test: PURGE PASSED ==="

test-grace:
	@echo "=== Test: Grace period (backend down) ==="
	@./test/e2e/compose-fixture.sh run --compose-file "$(CURDIR)/docker-compose.yml" --readiness-url http://localhost --ready-message "OK: Services are ready" --timeout 60 --restore-service web -- "$(CURDIR)/test/e2e/assert-compose-grace.sh"
	@echo "=== Test: Grace period PASSED ==="

test-hostile-static-cookie:
	@echo "=== Test: Hostile static asset strips cookies stays cacheable ==="
	@./test/e2e/run-hostile-scenario.sh static-cookie

test-hostile-forwarded-headers:
	@echo "=== Test: Hostile forwarded headers stay isolated from normal cache variants ==="
	@./test/e2e/run-hostile-scenario.sh forwarded-headers

test-hostile-static-cookie-canary:
	@echo "=== Test: Hostile static asset depends on shared cache policy ==="
	@set -euo pipefail; \
	log_file=$$(mktemp); \
	trap 'rm -f "$$log_file"' EXIT; \
	if HOSTILE_CACHE_POLICY_PATH="$$(pwd)/test/e2e/fixtures/cache-policy-static-cookie-pass.vcl" ./test/e2e/run-hostile-scenario.sh static-cookie >"$$log_file" 2>&1; then \
		echo "FAIL: hostile static-cookie scenario passed with a mutant shared cache policy"; \
		cat "$$log_file"; \
		exit 1; \
	fi; \
	if ! grep -Eq "first static asset request|second static asset request" "$$log_file"; then \
		echo "FAIL: hostile static-cookie canary should fail with semantic cache-domain assertion"; \
		cat "$$log_file"; \
		exit 1; \
	fi; \
	echo "OK: hostile static-cookie scenario failed under mutant shared cache policy"

test-hostile-account-cookie-isolation:
	@echo "=== Test: Hostile account requests cookies stay isolated per client ==="
	@./test/e2e/run-hostile-scenario.sh account-cookie

test-hostile-set-cookie-isolation:
	@echo "=== Test: Hostile Set-Cookie responses not shared across clients ==="
	@./test/e2e/run-hostile-scenario.sh set-cookie

test-hostile-query-suffix:
	@echo "=== Test: Hostile dynamic URLs with static-extension query values keep cookies per client ==="
	@./test/e2e/run-hostile-scenario.sh query-suffix

test-hostile-query-suffix-canary:
	@echo "=== Test: Hostile query-suffix depends on path-only static matching ==="
	@set -euo pipefail; \
	log_file=$$(mktemp); \
	trap 'rm -f "$$log_file"' EXIT; \
	if HOSTILE_CACHE_POLICY_PATH="$$(pwd)/test/e2e/fixtures/cache-policy-query-suffix-cached.vcl" ./test/e2e/run-hostile-scenario.sh query-suffix >"$$log_file" 2>&1; then \
		echo "FAIL: hostile query-suffix scenario passed with a mutant shared cache policy"; \
		cat "$$log_file"; \
		exit 1; \
	fi; \
	if ! grep -Eq "query-suffix request" "$$log_file"; then \
		echo "FAIL: hostile query-suffix canary should fail with semantic cache-domain assertion"; \
		cat "$$log_file"; \
		exit 1; \
	fi; \
	echo "OK: hostile query-suffix scenario failed under mutant shared cache policy"

test-hostile-accept-encoding:
	@echo "=== Test: Hostile origin sees correct Accept-Encoding normalization ==="
	@./test/e2e/run-hostile-scenario.sh accept-encoding

test-hostile-accept-encoding-canary:
	@echo "=== Test: Hostile accept-encoding depends on case-insensitive normalization ==="
	@set -euo pipefail; \
	log_file=$$(mktemp); \
	trap 'rm -f "$$log_file"' EXIT; \
	if HOSTILE_CACHE_POLICY_PATH="$$(pwd)/test/e2e/fixtures/cache-policy-accept-encoding-case-sensitive.vcl" ./test/e2e/run-hostile-scenario.sh accept-encoding >"$$log_file" 2>&1; then \
		echo "FAIL: hostile accept-encoding scenario passed with a mutant shared cache policy"; \
		cat "$$log_file"; \
		exit 1; \
	fi; \
	if ! grep -Eq "gzip-title-case origin request" "$$log_file"; then \
		echo "FAIL: hostile accept-encoding canary should fail with semantic cache-domain assertion"; \
		cat "$$log_file"; \
		exit 1; \
	fi; \
	echo "OK: hostile accept-encoding scenario failed under mutant shared cache policy"

test-hostile-deflate-encoding:
	@echo "=== Test: Cached deflate is not served to clients that do not accept it ==="
	@./test/e2e/run-hostile-scenario.sh deflate-encoding

test-hostile-deflate-encoding-canary:
	@echo "=== Test: Deflate isolation depends on a separate cache object ==="
	@set -euo pipefail; \
	log_file=$$(mktemp); \
	trap 'rm -f "$$log_file"' EXIT; \
	if HOSTILE_CACHE_POLICY_PATH="$$(pwd)/test/e2e/fixtures/cache-policy-deflate-shared-object.vcl" ./test/e2e/run-hostile-scenario.sh deflate-encoding >"$$log_file" 2>&1; then \
		echo "FAIL: hostile deflate-encoding scenario passed with a shared deflate object"; \
		cat "$$log_file"; \
		exit 1; \
	fi; \
	if ! grep -Eq "gzip client after deflate" "$$log_file"; then \
		echo "FAIL: hostile deflate-encoding canary should fail with semantic cache-domain assertion"; \
		cat "$$log_file"; \
		exit 1; \
	fi; \
	echo "OK: hostile deflate-encoding scenario failed under a shared deflate object"

test-compose-fixture-lifecycle:
	@echo "=== Test: Compose fixture lifecycle contract ==="
	@./test/e2e/assert-compose-fixture-lifecycle.sh

test-e2e-scenario-config:
	@echo "=== Test: E2E hostile scenario config ==="
	@./test/e2e/assert-scenario-compose-config.sh

test-e2e-harness-module:
	@echo "=== Test: E2E harness module ==="
	@./test/e2e/assert-e2e-harness-module.sh

.PHONY: test-grace-5xx
test-grace-5xx:
	@echo "=== Test: Origin 5xx preserves graced pages ==="
	@IMAGE="$(IMAGE)" python3 ./test/e2e/assert-grace-5xx.py

test-5xx-not-cached:
	@echo "=== Test: Backend 5xx responses not served from cache ==="
	@./test/e2e/run-hostile-scenario.sh 5xx

test-purge-unauthorized:
	@echo "=== Test: Unauthorized PURGE outside ACL returns 405 ==="
	@./test/e2e/run-hostile-scenario.sh purge-acl

test-post-not-cached:
	@echo "=== Test: POST cached URL bypasses cache hits origin ==="
	@./test/e2e/run-hostile-scenario.sh post

test-hostile-post-canary:
	@echo "=== Test: Hostile POST scenario depends on mutation invalidation and cookie preservation ==="
	@set -euo pipefail; \
	log_file=$$(mktemp); \
	trap 'rm -f "$$log_file"' EXIT; \
	if HOSTILE_CACHE_POLICY_PATH="$$(pwd)/test/e2e/fixtures/cache-policy-post-cookie-strip.vcl" ./test/e2e/run-hostile-scenario.sh post >"$$log_file" 2>&1; then \
		echo "FAIL: hostile post scenario passed with a mutant shared cache policy"; \
		cat "$$log_file"; \
		exit 1; \
	fi; \
	if ! grep -Eq "GET after successful POST|POST request with Cookie" "$$log_file"; then \
		echo "FAIL: hostile post canary should fail with semantic cache-domain assertion"; \
		cat "$$log_file"; \
		exit 1; \
	fi; \
	echo "OK: hostile post scenario failed under mutant shared cache policy"

test-grace-stale:
	@echo "=== Test: Grace serves stale cached object when backend is unavailable ==="
	@./test/e2e/run-hostile-scenario.sh grace

test-hostile-vary-star:
	@echo "=== Test: Hostile backend Vary: * responses are not cached (RFC 9111 §4.1) ==="
	@./test/e2e/run-hostile-scenario.sh vary-star

test-hostile-vary-star-canary:
	@echo "=== Test: Hostile Vary: * depends on shared cache policy ==="
	@set -euo pipefail; \
	log_file=$$(mktemp); \
	trap 'rm -f "$$log_file"' EXIT; \
	if HOSTILE_CACHE_POLICY_PATH="$$(pwd)/test/e2e/fixtures/cache-policy-vary-star-cached.vcl" ./test/e2e/run-hostile-scenario.sh vary-star >"$$log_file" 2>&1; then \
		echo "FAIL: hostile vary-star scenario passed with a mutant shared cache policy"; \
		cat "$$log_file"; \
		exit 1; \
	fi; \
	if ! grep -Eq "second vary-star request" "$$log_file"; then \
		echo "FAIL: hostile vary-star canary should fail with semantic cache-domain assertion"; \
		cat "$$log_file"; \
		exit 1; \
	fi; \
	echo "OK: hostile vary-star scenario failed under mutant shared cache policy"

test-hostile-authorization:
	@echo "=== Test: Hostile backend Authorization header requests not cached (RFC 9111 §3.5) ==="
	@./test/e2e/run-hostile-scenario.sh authorization

test-hostile-authorization-canary:
	@echo "=== Test: Hostile Authorization depends on shared cache policy ==="
	@set -euo pipefail; \
	log_file=$$(mktemp); \
	trap 'rm -f "$$log_file"' EXIT; \
	if HOSTILE_CACHE_POLICY_PATH="$$(pwd)/test/e2e/fixtures/cache-policy-authorization-cached.vcl" ./test/e2e/run-hostile-scenario.sh authorization >"$$log_file" 2>&1; then \
		echo "FAIL: hostile authorization scenario passed with a mutant shared cache policy"; \
		cat "$$log_file"; \
		exit 1; \
	fi; \
	if ! grep -Eq "bob auth request" "$$log_file"; then \
		echo "FAIL: hostile authorization canary should fail with semantic cache-domain assertion"; \
		cat "$$log_file"; \
		exit 1; \
	fi; \
	echo "OK: hostile authorization scenario failed under mutant shared cache policy"

test-hostile-zero-ttl:
	@echo "=== Test: Hostile backend zero-freshness static assets not cached as fresh (RFC 9111) ==="
	@./test/e2e/run-hostile-scenario.sh zero-ttl

test-hostile-zero-ttl-canary:
	@echo "=== Test: Hostile zero-freshness static TTL depends on shared cache policy ==="
	@set -euo pipefail; \
	log_file=$$(mktemp); \
	trap 'rm -f "$$log_file"' EXIT; \
	if HOSTILE_CACHE_POLICY_PATH="$$(pwd)/test/e2e/fixtures/cache-policy-zero-ttl-cached.vcl" ./test/e2e/run-hostile-scenario.sh zero-ttl >"$$log_file" 2>&1; then \
		echo "FAIL: hostile zero-ttl scenario passed with a mutant shared cache policy"; \
		cat "$$log_file"; \
		exit 1; \
	fi; \
	if ! grep -Eq "second request" "$$log_file"; then \
		echo "FAIL: hostile zero-ttl canary should fail with semantic cache-domain assertion"; \
		cat "$$log_file"; \
		exit 1; \
	fi; \
	echo "OK: hostile zero-ttl scenario failed under mutant shared cache policy"

test-hostile-invalid-expires-canary:
	@echo "=== Test: Hostile invalid-Expires static TTL depends on shared cache policy ==="
	@set -euo pipefail; \
	log_file=$$(mktemp); \
	trap 'rm -f "$$log_file"' EXIT; \
	if HOSTILE_CACHE_POLICY_PATH="$$(pwd)/test/e2e/fixtures/cache-policy-invalid-expires-cached.vcl" ./test/e2e/run-hostile-scenario.sh zero-ttl >"$$log_file" 2>&1; then \
		echo "FAIL: hostile zero-ttl scenario passed with a policy that ignores invalid Expires"; \
		cat "$$log_file"; \
		exit 1; \
	fi; \
	if ! grep -Eq "expires-zero.css second request" "$$log_file"; then \
		echo "FAIL: invalid-Expires canary should fail on the expires-zero.css assertion"; \
		cat "$$log_file"; \
		exit 1; \
	fi; \
	echo "OK: hostile zero-ttl scenario failed under a policy that ignores invalid Expires"

test-hostile-nonstatic-invalid-expires-canary:
	@echo "=== Test: Hostile non-static invalid-Expires depends on shared cache policy ==="
	@set -euo pipefail; \
	log_file=$$(mktemp); \
	trap 'rm -f "$$log_file"' EXIT; \
	if HOSTILE_CACHE_POLICY_PATH="$$(pwd)/test/e2e/fixtures/cache-policy-nonstatic-invalid-expires-cached.vcl" ./test/e2e/run-hostile-scenario.sh zero-ttl >"$$log_file" 2>&1; then \
		echo "FAIL: hostile zero-ttl scenario passed with a policy that ignores invalid Expires on non-static URLs"; \
		cat "$$log_file"; \
		exit 1; \
	fi; \
	if ! grep -Eq "expires-zero second request" "$$log_file"; then \
		echo "FAIL: non-static invalid-Expires canary should fail on the /page/expires-zero assertion"; \
		cat "$$log_file"; \
		exit 1; \
	fi; \
	echo "OK: hostile zero-ttl scenario failed under a policy that only handles static invalid Expires"

test-hostile-surrogate-esi:
	@echo "=== Test: Hostile ESI Surrogate-Control advertisement does not disable Cache-Control private/no-store ==="
	@./test/e2e/run-hostile-scenario.sh surrogate-esi-nostore

test-hostile-surrogate-esi-canary:
	@echo "=== Test: Hostile Surrogate-Control ESI handling depends on shared cache policy ==="
	@set -euo pipefail; \
	log_file=$$(mktemp); \
	trap 'rm -f "$$log_file"' EXIT; \
	if HOSTILE_CACHE_POLICY_PATH="$$(pwd)/test/e2e/fixtures/cache-policy-surrogate-esi-cached.vcl" ./test/e2e/run-hostile-scenario.sh surrogate-esi-nostore >"$$log_file" 2>&1; then \
		echo "FAIL: hostile surrogate-esi-nostore scenario passed with a mutant shared cache policy"; \
		cat "$$log_file"; \
		exit 1; \
	fi; \
	if ! grep -Eq "private-esi second request" "$$log_file"; then \
		echo "FAIL: hostile surrogate-esi-nostore canary should fail with semantic cache-domain assertion"; \
		cat "$$log_file"; \
		exit 1; \
	fi; \
	echo "OK: hostile surrogate-esi-nostore scenario failed under mutant shared cache policy"

test-hostile-revalidate:
	@echo "=== Test: Hostile revalidation directives prohibit stale grace serving (RFC 9111) ==="
	@./test/e2e/run-hostile-scenario.sh revalidate

test-hostile-revalidate-canary:
	@echo "=== Test: Hostile revalidation directives depend on shared cache policy ==="
	@set -euo pipefail; \
	log_file=$$(mktemp); \
	trap 'rm -f "$$log_file"' EXIT; \
	if HOSTILE_CACHE_POLICY_PATH="$$(pwd)/test/e2e/fixtures/cache-policy-revalidate-stale.vcl" ./test/e2e/run-hostile-scenario.sh revalidate >"$$log_file" 2>&1; then \
		echo "FAIL: hostile revalidate scenario passed with a mutant shared cache policy"; \
		cat "$$log_file"; \
		exit 1; \
	fi; \
	if ! grep -Eq "revalidate must-revalidate must contact origin" "$$log_file"; then \
		echo "FAIL: hostile revalidate canary should fail with semantic cache-domain assertion"; \
		cat "$$log_file"; \
		exit 1; \
	fi; \
	echo "OK: hostile revalidate scenario failed under mutant shared cache policy"

test-hostile-unsafe-location:
	@echo "=== Test: Hostile Location/Content-Location invalidation on unsafe methods (RFC 9111 §4.4) ==="
	@./test/e2e/run-hostile-scenario.sh unsafe-location

test-hostile-unsafe-location-canary:
	@echo "=== Test: Hostile unsafe-method referenced-URI invalidation depends on shared cache policy ==="
	@set -euo pipefail; \
	log_file=$$(mktemp); \
	trap 'rm -f "$$log_file"' EXIT; \
	if HOSTILE_CACHE_POLICY_PATH="$$(pwd)/test/e2e/fixtures/cache-policy-location-invalidation-stripped.vcl" ./test/e2e/run-hostile-scenario.sh unsafe-location >"$$log_file" 2>&1; then \
		echo "FAIL: hostile unsafe-location scenario passed with a mutant shared cache policy"; \
		cat "$$log_file"; \
		exit 1; \
	fi; \
	if ! grep -Eq "mkcol-location target after MKCOL cache miss, got" "$$log_file"; then \
		echo "FAIL: hostile unsafe-location canary should fail with semantic cache-domain assertion"; \
		cat "$$log_file"; \
		exit 1; \
	fi; \
	echo "OK: hostile unsafe-location scenario failed under mutant shared cache policy"

test-perf:
	@echo "=== Test: Performance and caching effectiveness ==="
	@set -euo pipefail; \
	trap "docker compose down --remove-orphans >/dev/null 2>&1" EXIT; \
	docker compose up -d --build; \
	echo "Waiting for services to be ready..."; \
	timeout=60; \
	while [ $$timeout -gt 0 ]; do \
		if curl -sf --max-time 10 http://localhost >/dev/null 2>&1; then \
			echo "OK: Services are ready"; \
			break; \
		fi; \
		sleep 2; \
		timeout=$$((timeout - 2)); \
	done; \
	if [ $$timeout -eq 0 ]; then \
		echo "FAIL: Services did not become ready within 60s"; \
		docker compose logs; \
		exit 1; \
	fi; \
	echo ""; \
	echo "=== Performance Test: Cache MISS (uncached requests) ==="; \
	echo "Testing with 1000 requests, 50 concurrent..."; \
	ab -n 1000 -c 50 -q http://localhost/?cachebust=$$(openssl rand -hex 8) 2>&1 | grep -E '(Requests per second|Time per request|Failed requests)'; \
	miss_rps=$$(ab -n 1000 -c 50 -q http://localhost/?cachebust=$$(openssl rand -hex 8) 2>&1 | grep 'Requests per second' | awk '{print $$4}'); \
	echo "Cache MISS performance: $$miss_rps req/sec"; \
	echo ""; \
	echo "=== Performance Test: Cache HIT (cached requests) ==="; \
	test_url="http://localhost/?perf-test=$$(openssl rand -hex 8)"; \
	echo "Priming cache..."; \
	curl -sf --max-time 10 "$$test_url" >/dev/null; \
	cache=$$(curl -sI --max-time 10 "$$test_url" | grep -i x-cache); \
	if ! echo "$$cache" | grep -qi HIT; then \
		echo "FAIL: Cache not warming properly: $$cache"; \
		exit 1; \
	fi; \
	echo "OK: Cache primed"; \
	echo "Testing with 1000 requests, 50 concurrent..."; \
	ab -n 1000 -c 50 -q "$$test_url" 2>&1 | grep -E '(Requests per second|Time per request|Failed requests)'; \
	hit_rps=$$(ab -n 1000 -c 50 -q "$$test_url" 2>&1 | grep 'Requests per second' | awk '{print $$4}'); \
	echo "Cache HIT performance: $$hit_rps req/sec"; \
	echo ""; \
	echo "=== Performance Validation ==="; \
	improvement=$$(awk "BEGIN {printf \"%.2f\", ($$hit_rps / $$miss_rps)}"); \
	echo "Cache HIT is $$improvement times faster than MISS"; \
	if [ $$(awk "BEGIN {print ($$hit_rps <= $$miss_rps)}") -eq 1 ]; then \
		echo "FAIL: Cache HITs ($$hit_rps req/sec) should be faster than MISSes ($$miss_rps req/sec)"; \
		exit 1; \
	fi; \
	echo "OK: Cache HITs are measurably faster than MISSes"; \
	echo ""; \
	echo "=== Concurrency stress test ==="; \
	echo "Testing with 2000 requests, 100 concurrent..."; \
	ab -n 2000 -c 100 -q "$$test_url" 2>&1 | grep -E '(Requests per second|Failed requests)'; \
	concurrent_rps=$$(ab -n 2000 -c 100 -q "$$test_url" 2>&1 | grep 'Requests per second' | awk '{print $$4}'); \
	echo "High concurrency performance: $$concurrent_rps req/sec"; \
	if [ $$(ab -n 2000 -c 100 -q "$$test_url" 2>&1 | grep 'Failed requests' | awk '{print $$3}') -gt 0 ]; then \
		echo "FAIL: Failed requests under load"; \
		exit 1; \
	fi; \
	echo "OK: No failed requests under high concurrency"; \
	echo ""; \
	echo "=== Performance Summary ==="; \
	echo "  Cache MISS: $$miss_rps req/sec"; \
	echo "  Cache HIT:  $$hit_rps req/sec"; \
	echo "  High load:  $$concurrent_rps req/sec"; \
	echo "  Speedup:    $${improvement}x"; \
	echo ""; \
	echo "Note: With fast backends like nginx, cache speedup may be modest."; \
	echo "The key benefit is reduced backend load and consistent performance under high concurrency."; \
	echo ""; \
	echo "=== Test: Performance and caching effectiveness PASSED ==="

# test-campaign-runtime-health: checks campaign runtime-health snapshots and the
# stress execution result against real start.sh runtimes, varnishstat and sockets.
test-campaign-runtime-health: build
	@echo "=== Test: Campaign runtime-health interface ==="
	@set -euo pipefail; \
	docker build --build-arg VARNISH_IMAGE=$(IMAGE) -t varnish-campaign:latest test/campaign >/dev/null; \
	name="$(CONTAINER_PREFIX)-campaign-health-$$(openssl rand -hex 4)"; \
	trap "docker rm -f $$name >/dev/null 2>&1 || true" EXIT; \
	docker run --rm --name $$name \
		--cpus 1 \
		--memory 512m \
		--pids-limit 500 \
		-v "$$(pwd)/test/campaign:/campaign:ro" \
		-e PYTHONDONTWRITEBYTECODE=1 \
		varnish-campaign:latest python3 /campaign/assert_runtime_health.py

# test-campaign-report: checks that every campaign phase returns a checked result
# and that the orchestrator persists it as each phase finishes, including when a
# phase fails, against real orchestrator runs, start.sh runtimes and sockets.
test-campaign-report: build
	@echo "=== Test: Campaign phase execution and report boundary ==="
	@set -euo pipefail; \
	docker build --build-arg VARNISH_IMAGE=$(IMAGE) -t varnish-campaign:latest test/campaign >/dev/null; \
	name="$(CONTAINER_PREFIX)-campaign-report-$$(openssl rand -hex 4)"; \
	trap "docker rm -f $$name >/dev/null 2>&1 || true" EXIT; \
	docker run --rm --name $$name \
		--cpus 2 \
		--memory 2g \
		--memory-swap 2g \
		--pids-limit 1000 \
		-v "$$(pwd)/test/campaign:/campaign:ro" \
		-v "$$(pwd)/test/e2e/fixtures:/fixtures:ro" \
		-e PYTHONDONTWRITEBYTECODE=1 \
		-e CAMPAIGN_DISPOSABLE_CONTAINER=1 \
		varnish-campaign:latest sh -ec 'python3 /campaign/assert_http_client.py; python3 /campaign/assert_command_results.py; python3 /campaign/assert_campaign_report.py'

.PHONY: test-campaign-origin-observation
test-campaign-origin-observation: build
	@echo "=== Test: Request-correlated campaign origin observations ==="
	@set -euo pipefail; \
	docker build --build-arg VARNISH_IMAGE=$(IMAGE) -t varnish-campaign:latest test/campaign >/dev/null; \
	name="$(CONTAINER_PREFIX)-campaign-origin-$$(openssl rand -hex 4)"; \
	trap "docker rm -f $$name >/dev/null 2>&1 || true" EXIT; \
	docker run --rm --name $$name --cpus 1 --memory 512m --pids-limit 500 \
		-v "$$(pwd)/test/campaign:/campaign:ro" \
		-e PYTHONDONTWRITEBYTECODE=1 \
		varnish-campaign:latest python3 /campaign/assert_origin_observation.py --varnish

test-campaign: build
	@echo "=== Test: Long and vigorous bug-finding campaign (resource-capped container) ==="
	@set -euo pipefail; \
	docker build --build-arg VARNISH_IMAGE=$(IMAGE) -t varnish-campaign:latest test/campaign >/dev/null; \
	docker run --rm \
		--cpus 2 \
		--memory 2g \
		--memory-swap 2g \
		--pids-limit 1000 \
		-v "$$(pwd)/test/campaign:/campaign" \
		-v "$$(pwd)/cache-policy.vcl:/etc/varnish/cache-policy.vcl:ro" \
		varnish-campaign:latest

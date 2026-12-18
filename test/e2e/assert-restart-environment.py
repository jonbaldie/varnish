#!/usr/bin/env python3
"""Exercise the documented restart and recreate paths with real containers."""

from __future__ import annotations

import os
import pathlib
import re
import secrets
import shutil
import socket
import subprocess
import tempfile
import time


ROOT = pathlib.Path(__file__).resolve().parents[2]


def fail(message: str) -> None:
    raise AssertionError(message)


def main() -> None:
    project = "varnish190" + secrets.token_hex(4)
    image = f"varnish-190-{project}:latest"

    with tempfile.TemporaryDirectory(prefix="varnish-restart-environment-") as temp_name:
        context = pathlib.Path(temp_name)
        for name in ("web1", "web2"):
            origin = context / name
            origin.mkdir()
            (origin / "index.html").write_text(f"who={name}\n")

        policy = context / "cache-policy.vcl"
        shutil.copy2(ROOT / "cache-policy.vcl", policy)

        with socket.socket() as listener:
            listener.bind(("127.0.0.1", 0))
            host_port = listener.getsockname()[1]

        compose_file = context / "compose.yml"

        def write_compose(backend_host: str) -> None:
            compose_file.write_text(
                f"""services:
  varnish:
    build:
      context: {ROOT}
    image: {image}
    ports:
      - "127.0.0.1:{host_port}:80"
    deploy:
      resources:
        limits:
          cpus: "1.0"
          memory: 2G
          pids: 512
    environment:
      VARNISH_BACKEND_HOST: {backend_host}
      VARNISH_BACKEND_PORT: "80"
      VARNISH_BACKEND_PROBE_PATH: /
    volumes:
      - {policy}:/etc/varnish/cache-policy.vcl:ro
    depends_on:
      - web1
      - web2
    restart: unless-stopped
    cap_drop:
      - ALL
    cap_add:
      - NET_BIND_SERVICE
  web1:
    image: nginx:alpine
    volumes:
      - {context / "web1"}:/usr/share/nginx/html:ro
    deploy:
      resources:
        limits:
          cpus: "0.5"
          memory: 256M
          pids: 100
  web2:
    image: nginx:alpine
    volumes:
      - {context / "web2"}:/usr/share/nginx/html:ro
    deploy:
      resources:
        limits:
          cpus: "0.5"
          memory: 256M
          pids: 100
"""
            )

        environment = os.environ.copy()
        environment["COMPOSE_PARALLEL_LIMIT"] = "1"

        def command(*args: str, check: bool = True) -> str:
            result = subprocess.run(
                args,
                cwd=context,
                env=environment,
                check=False,
                text=True,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
            )
            if check and result.returncode:
                excerpt = "\n".join(result.stdout.splitlines()[-60:])
                fail(f"command failed ({result.returncode}): {' '.join(args)}\n{excerpt}")
            return result.stdout.strip()

        def compose(*args: str, check: bool = True) -> str:
            return command(
                "docker",
                "compose",
                "--progress",
                "quiet",
                "-p",
                project,
                "-f",
                str(compose_file),
                *args,
                check=check,
            )

        def container_id() -> str:
            return compose("ps", "-q", "varnish")

        def backend_environment(container: str) -> str:
            output = command(
                "docker",
                "inspect",
                "--format",
                "{{range .Config.Env}}{{println .}}{{end}}",
                container,
            )
            prefix = "VARNISH_BACKEND_HOST="
            matches = [
                line.removeprefix(prefix)
                for line in output.splitlines()
                if line.startswith(prefix)
            ]
            if len(matches) != 1:
                fail(f"container does not have one backend environment value:\n{output}")
            return matches[0]

        def request(label: str) -> str:
            url = f"http://127.0.0.1:{host_port}/?restart-case={label}-{secrets.token_hex(6)}"
            last_output = ""
            for _ in range(60):
                result = subprocess.run(
                    ["curl", "-sS", "--max-time", "3", "-D", "-", url],
                    text=True,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.DEVNULL,
                )
                last_output = result.stdout
                if result.returncode == 0 and re.search(r"(?mi)^HTTP/[^ ]+ 200\b", last_output):
                    return last_output
                time.sleep(0.5)
            fail(f"Varnish did not serve {label}\n{last_output}")

        def require_response(response: str, origin: str, marker: str | None = None) -> None:
            if f"who={origin}" not in response:
                fail(f"expected {origin}, got response:\n{response}")
            if not re.search(r"(?mi)^X-Cache:\s*MISS\s*$", response):
                fail(f"expected cache-busting request to miss:\n{response}")
            if marker and not re.search(
                rf"(?mi)^X-Restart-Policy:\s*{re.escape(marker)}\s*$",
                response,
            ):
                fail(f"expected policy marker {marker!r}:\n{response}")

        write_compose("web1")
        try:
            compose("up", "-d", "--build")
            initial_container = container_id()
            if not initial_container or backend_environment(initial_container) != "web1":
                fail("initial Compose service did not use web1")
            initial_response = request("initial")
            require_response(initial_response, "web1")

            write_compose("web2")
            compose("restart", "varnish")
            restarted_container = container_id()
            if restarted_container != initial_container:
                fail("docker compose restart unexpectedly recreated the container")
            if backend_environment(restarted_container) != "web1":
                fail("restart replaced the original container environment")
            restarted_response = request("after-restart")
            require_response(restarted_response, "web1")

            compose("up", "-d", "varnish")
            recreated_container = container_id()
            if not recreated_container or recreated_container == initial_container:
                fail("docker compose up did not recreate the changed Varnish service")
            if backend_environment(recreated_container) != "web2":
                fail("recreated Compose service did not use web2")
            recreated_response = request("after-recreate")
            require_response(recreated_response, "web2")

            policy_text = policy.read_text()
            hook = "sub vcl_deliver {"
            if policy_text.count(hook) != 1:
                fail("cache-policy.vcl must define one vcl_deliver subroutine")
            policy.write_text(
                policy_text.replace(
                    hook,
                    hook + '\n    set resp.http.X-Restart-Policy = "edited";',
                    1,
                )
            )
            compose("restart", "varnish")
            policy_container = container_id()
            if policy_container != recreated_container:
                fail("restart unexpectedly recreated the container during the policy control")
            policy_response = request("after-policy-restart")
            require_response(policy_response, "web2", "edited")

            print("OK: restart reloads mounted policy; recreate applies backend environment")
        finally:
            compose("down", "-v", "--remove-orphans", check=False)
            command("docker", "image", "rm", image, check=False)


if __name__ == "__main__":
    try:
        main()
    except (AssertionError, subprocess.SubprocessError) as error:
        print(f"FAIL: {error}")
        raise SystemExit(1)

#!/usr/bin/env python3
"""Check that restart documentation distinguishes files from environment."""

from __future__ import annotations

from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
README = ROOT / "README.md"


def fail(message: str) -> None:
    raise AssertionError(message)


def main() -> None:
    readme = README.read_text()
    heading = "## Restarting Varnish"
    start = readme.find(heading)
    if start == -1:
        fail(f"{README.name} is missing {heading!r}")

    next_heading = readme.find("\n## ", start + len(heading))
    section = readme[start:] if next_heading == -1 else readme[start:next_heading]

    required = {
        "the standalone restart command": "docker restart <container-name>",
        "the Compose restart command": "docker compose restart varnish",
        "the in-container service warning": "sudo service varnish restart",
        "the mounted-policy explanation": "re-reads bind-mounted files",
        "the environment immutability warning": (
            "Restarting a container does not apply changed `VARNISH_BACKEND_*` values."
        ),
        "the Compose recreate command": "docker compose up -d",
        "the standalone removal command": "docker rm -f <container-name>",
        "the standalone recreate example": "-e VARNISH_BACKEND_HOST=<backend-host>",
    }
    for description, fragment in required.items():
        if fragment not in section:
            fail(f"restart section is missing {description}: {fragment}")

    false_claim = (
        "If you changed mounted cache policy or backend environment values, "
        "restart the container"
    )
    if false_claim in section:
        fail("restart section still treats backend environment changes as file mounts")

    print("OK: README distinguishes restart from environment recreation")


if __name__ == "__main__":
    try:
        main()
    except AssertionError as error:
        print(f"FAIL: {error}")
        raise SystemExit(1)

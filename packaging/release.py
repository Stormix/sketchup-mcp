"""Select the version to release, if package.blood has one that is not tagged yet."""

import os
from pathlib import Path
import re
import subprocess


def numbers(version):
    return tuple(map(int, version.split(".")))


stable = r"[0-9]+\.[0-9]+\.[0-9]+"
match = re.search(rf'^\s*version: "({stable})"', Path("package.blood").read_text(encoding="utf-8"), re.M)
if not match:
    raise SystemExit("Expected a stable version in package.blood")
version = match[1]

tags = subprocess.check_output(["git", "tag", "--list", "v*"], encoding="utf-8").splitlines()
released = [tag[1:] for tag in tags if re.fullmatch(stable, tag[1:])]
if version in released:
    print(f"{version} is already released")
    raise SystemExit(0)
if any(numbers(other) > numbers(version) for other in released):
    raise SystemExit(f"Cannot release {version} after a newer version")

sections = re.split(r"^## ", Path("CHANGELOG.md").read_text(encoding="utf-8"), flags=re.M)
heading, _, notes = sections[1].partition("\n") if len(sections) > 1 else ("", "", "")
if heading.split()[:1] != [version] or not notes.strip():
    raise SystemExit(f"Expected release notes for {version} at the top of CHANGELOG.md")

Path("notes.md").write_text(notes.strip() + "\n", encoding="utf-8")
with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
    print(f"version={version}", file=output)

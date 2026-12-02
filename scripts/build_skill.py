#!/usr/bin/env python3
"""Validate the skill payload and build the distributable .skill file.

    python scripts/build_skill.py            # validate + build into dist/
    python scripts/build_skill.py --check    # validate only

Self-contained on purpose: CI should not depend on a tool that lives in
somebody's ~/.claude directory. PyYAML is used when it is available and a
small parser covers the two fields we care about when it is not.

The repository root IS the skill (a single-skill repo, SKILL.md at the root),
but the package deliberately carries only the runtime payload - SKILL.md,
references/ and scripts/. README, CHANGELOG, the demo GIF, the CI workflow and
the test assets are repository furniture, not something an agent needs in its
context window.
"""

import io
import os
import re
import sys
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
SKILL_NAME = "windows-network-ops"
SKILL_DIR = ROOT
DIST = os.path.join(ROOT, "dist")
PAYLOAD = ("SKILL.md", "references", "scripts")
REQUIRED_FILES = (
    "SKILL.md",
    "references/diagnosis-playbook.md",
    "scripts/net-audit.ps1",
    "scripts/net-common.ps1",
    "scripts/apply-net-tweaks.ps1",
    "scripts/net-profile.ps1",
    "scripts/offline-baseline.ps1",
    "scripts/verify-skill.ps1",
)

PROBLEMS = []


def fail(message):
    PROBLEMS.append(message)
    print("  FAIL %s" % message)


def ok(message):
    print("  ok   %s" % message)


def read_frontmatter(text):
    """Return (name, description) from a SKILL.md frontmatter block."""
    if not text.startswith("---"):
        return None, None
    end = text.find("\n---", 3)
    if end == -1:
        return None, None
    block = text[3:end]
    try:
        import yaml  # optional
        data = yaml.safe_load(block) or {}
        return data.get("name"), data.get("description")
    except ImportError:
        pass
    name = description = None
    lines = block.split("\n")
    for i, line in enumerate(lines):
        if line.startswith("name:"):
            name = line.split(":", 1)[1].strip()
        elif line.startswith("description:"):
            rest = line.split(":", 1)[1].strip()
            if rest in (">-", ">", "|", "|-"):
                parts = []
                for follow in lines[i + 1:]:
                    if follow.startswith(("  ", "\t")):
                        parts.append(follow.strip())
                    else:
                        break
                description = " ".join(parts)
            else:
                description = rest
    return name, description


def main():
    check_only = "--check" in sys.argv

    print("structure")
    for rel in REQUIRED_FILES:
        if not os.path.isfile(os.path.join(SKILL_DIR, rel)):
            fail("%s is missing" % rel)
    if not PROBLEMS:
        ok("every script and reference is present")

    print("frontmatter")
    text = io.open(os.path.join(SKILL_DIR, "SKILL.md"), encoding="utf-8").read()
    name, description = read_frontmatter(text)
    if not name:
        fail("frontmatter has no name")
    elif name != SKILL_NAME:
        fail("frontmatter name is %r, expected %r" % (name, SKILL_NAME))
    else:
        ok("name is %r" % name)

    if not description:
        fail("frontmatter has no description")
    else:
        ok("description is %d characters" % len(description))
        if len(description) > 1024:
            fail("description is longer than 1024 characters")
        lowered = description.lower()
        for word in ("when", "use"):
            if word not in lowered:
                fail("description does not say %r when to use the skill" % word)
        if len(description) < 80:
            fail("description is too thin to trigger reliably")

    print("hygiene")
    # The package must not smuggle repository furniture into the agent's
    # context window.
    for noise in ("README.md", "README.en.md", "CHANGELOG.md"):
        if os.path.isfile(os.path.join(SKILL_DIR, noise)):
            print("  ok   %s is excluded from the package" % noise)

    for folder, dirs, _files in os.walk(os.path.join(SKILL_DIR, "scripts")):
        for d in list(dirs):
            if d == "__pycache__":
                import shutil
                shutil.rmtree(os.path.join(folder, d), ignore_errors=True)
                dirs.remove(d)

    if PROBLEMS:
        print("\n%d problem(s) found" % len(PROBLEMS))
        return 1
    print("\nskill is valid")

    if check_only:
        return 0

    print("\nbuilding the package")
    if not os.path.isdir(DIST):
        os.makedirs(DIST)
    target = os.path.join(DIST, "%s.skill" % SKILL_NAME)
    if os.path.exists(target):
        os.remove(target)
    with zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED) as zf:
        for entry in PAYLOAD:
            full = os.path.join(SKILL_DIR, entry)
            if os.path.isfile(full):
                zf.write(full, os.path.join(SKILL_NAME, entry))
                continue
            for folder, _dirs, files in os.walk(full):
                for f in sorted(files):
                    if f.endswith(".pyc") or "__pycache__" in folder:
                        continue
                    if os.path.join(folder, f) == os.path.abspath(__file__):
                        # The builder itself is repository tooling, not payload.
                        continue
                    ffull = os.path.join(folder, f)
                    rel = os.path.join(
                        SKILL_NAME, os.path.relpath(ffull, SKILL_DIR)
                    ).replace(os.sep, "/")
                    zf.write(ffull, rel)
    print("wrote %s (%d bytes)" % (target, os.path.getsize(target)))
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""Self-contained SKILL.md frontmatter gate.

The skill-creator package ships a validator, but a published skill repo should
not depend on a package that only exists on the maintainer's machine. This
check is intentionally dependency-free (stdlib only) so CI can run it anywhere.

Usage:  python tests/validate_frontmatter.py [SKILL.md]
Exit:   0 = valid, 1 = invalid
"""
import os
import re
import sys

ALLOWED_FIELDS = {"name", "description"}


def fail(msg):
    print("[FAIL] %s" % msg)
    return False


def ok(msg):
    print("[PASS] %s" % msg)
    return True


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else "SKILL.md"
    if not os.path.isfile(path):
        fail("%s not found" % path)
        return 1

    # Explicit UTF-8 (and BOM-tolerant): on a GBK system locale the default
    # codec would abort with UnicodeDecodeError and turn a green skill into a
    # false failure.
    with open(path, encoding="utf-8-sig") as fh:
        text = fh.read()
    text = text.replace("\r\n", "\n")

    lines = text.split("\n")
    if not lines or lines[0].strip() != "---":
        fail("frontmatter must start with '---' on the first line")
        return 1

    end = None
    for i in range(1, len(lines)):
        if lines[i].strip() == "---":
            end = i
            break
    if end is None:
        fail("frontmatter block is not closed")
        return 1

    block = lines[1:end]
    body = "\n".join(lines[end + 1:])

    fields = {}
    i = 0
    while i < len(block):
        m = re.match(r"^([A-Za-z0-9_-]+):\s*(.*)$", block[i])
        if not m:
            i += 1
            continue
        key, value = m.group(1), m.group(2).strip()
        if value in (">", ">-", ">+", "|", "|-", "|+"):
            # YAML block scalar: the real value is on the following indented
            # lines. A naive "first line only" parser would read ">-" as the
            # description and call every skill too short.
            parts = []
            i += 1
            while i < len(block):
                nxt = block[i]
                if nxt.strip() and not nxt.startswith((" ", "\t")):
                    break
                parts.append(nxt.strip())
                i += 1
            fields[key] = " ".join(p for p in parts if p).strip()
            continue
        fields[key] = value
        i += 1

    good = True
    for required in ("name", "description"):
        if not fields.get(required, "").strip():
            good = fail("missing or empty frontmatter field: %s" % required) and good

    name = fields.get("name", "").strip().strip("'\"")
    if name:
        if not re.match(r"^[a-z0-9]+(-[a-z0-9]+)*$", name):
            good = fail("name must be lowercase kebab-case, got: %s" % name) and good
        else:
            good = ok("name is lowercase kebab-case: %s" % name) and good

    extra = set(fields) - ALLOWED_FIELDS
    if extra:
        good = fail("unexpected frontmatter fields: %s" % ", ".join(sorted(extra))) and good

    desc = fields.get("description", "")
    if len(desc) < 80:
        good = fail("description is too short to route reliably (%d chars)" % len(desc)) and good
    else:
        good = ok("description length %d chars" % len(desc)) and good

    if not body.strip():
        good = fail("SKILL.md body is empty") and good

    print("RESULT: %s" % ("OK" if good else "FAILED"))
    return 0 if good else 1


if __name__ == "__main__":
    sys.exit(main())

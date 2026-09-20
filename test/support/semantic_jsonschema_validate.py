#!/usr/bin/env python3
"""Draft-2020-12 validation of one semantic manifest document.

Reads the JSON document on stdin, validates it against the schema file given
as argv[1], prints every violation to stdout, and exits non-zero when the
document does not conform. Used by the ExUnit suite (and usable standalone
in CI) so the conformance claim rests on a real JSON Schema processor, not
on the in-suite structural checker.
"""
import json
import sys

from jsonschema import Draft202012Validator


def main() -> int:
    if len(sys.argv) not in (2, 3):
        print(
            "usage: semantic_jsonschema_validate.py <schema.json> [document.json]",
            file=sys.stderr,
        )
        return 2

    with open(sys.argv[1], "r", encoding="utf-8") as fh:
        schema = json.load(fh)

    if len(sys.argv) == 3:
        with open(sys.argv[2], "r", encoding="utf-8") as fh:
            document = json.load(fh)
    else:
        document = json.load(sys.stdin)

    Draft202012Validator.check_schema(schema)
    validator = Draft202012Validator(schema)

    errors = sorted(validator.iter_errors(document), key=lambda e: list(e.absolute_path))

    if not errors:
        print("OK")
        return 0

    for error in errors:
        path = "/".join(str(part) for part in error.absolute_path) or "<root>"
        print(f"[{path}] {error.message}")
        if error.context:
            for sub in error.context:
                sub_path = "/".join(str(part) for part in sub.absolute_path) or "<root>"
                print(f"    [{sub_path}] {sub.message}")

    return 1


if __name__ == "__main__":
    sys.exit(main())

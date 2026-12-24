"""Validate contributor definitions without fetching remote URLs."""
import argparse
import json
import sys
import re
from pathlib import Path

try:
    from jsonschema import Draft202012Validator, FormatChecker, ValidationError
except ModuleNotFoundError as error:
    raise SystemExit("Install validation dependencies with python3 -m pip install -r integrations/requirements-dev.txt") from error

root = Path(__file__).resolve().parent.parent
schema = json.loads((root / "schema" / "schema.json").read_text())
Draft202012Validator.check_schema(schema)
validator = Draft202012Validator(schema, format_checker=FormatChecker())


def validate_choices(connection):
    endpoint = connection.get("endpoint")
    if not isinstance(endpoint, dict) or endpoint["type"] != "select":
        return
    options = endpoint["options"]
    labels = {item["label"].strip() for item in options}
    urls = {item["value"] for item in options}
    if len(labels) != len(options) or len(urls) != len(options):
        raise ValueError("Duplicate MCP option label or URL")
    if any(segment in {".", ".."} for url in urls for segment in url.split("/")):
        raise ValueError("Use a normalized MCP URL")


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"Duplicate JSON key {key!r}")
        result[key] = value
    return result


def check_file(path, categories):
    if not re.fullmatch(r"[a-z][a-z0-9-]{0,63}\.json", path.name):
        raise ValueError("Invalid integration filename")
    data = json.loads(path.read_text(encoding="utf-8"), object_pairs_hook=unique_object)
    validator.validate(data)
    validate_choices(data["connection"])
    ids = [category["id"] for category in data["categories"]]
    if len(set(ids)) != len(ids):
        raise ValueError("Duplicate category")
    for category in data["categories"]:
        previous = categories.setdefault(category["id"], category["name"])
        if previous != category["name"]:
            raise ValueError(f"Conflicting category name for {category['id']} (expected {previous})")


def main():
    parser = argparse.ArgumentParser(description=__doc__, prog="bin/validate-integrations")
    parser.add_argument("files", nargs="*", type=Path, help="Candidate JSON files to check against the catalog")
    args = parser.parse_args()
    candidates = {path.name: path for path in args.files}
    if len(candidates) != len(args.files):
        parser.error("Provide only one file per integration filename")

    # Treat a candidate with an existing slug as a replacement, including outside the repo.
    existing = [path for path in sorted(root.glob("*.json")) if path.name not in candidates]
    files = [root / "schema" / "template.json", *existing, *args.files]
    categories = {}
    failed = False
    for path in files:
        try:
            check_file(path, categories)
        except ValidationError as error:
            # Avoid echoing submitted endpoint URLs or credentials into CI logs.
            detail = error.message if error.validator == "required" else f"failed {error.validator} check"
            print(f"{path} {error.json_path}: {detail}", file=sys.stderr)
            failed = True
        except (ValueError, OSError) as error:
            print(f"{path}: {error}", file=sys.stderr)
            failed = True
    if failed:
        return 1
    print(f"Validated {len(files) - 1} integrations and template.json")
    return 0


if __name__ == "__main__":
    sys.exit(main())

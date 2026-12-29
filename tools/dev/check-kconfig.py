#!/usr/bin/env python3
"""Check a kernel config against categories of pmaports' kconfigcheck.toml.

Usage: check-kconfig.py <kconfigcheck.toml> <config> <version> <category>...
"""

import operator
import re
import sys
import tomllib

COMPARE = {
    "<": operator.lt,
    ">": operator.gt,
    "<=": operator.le,
    ">=": operator.ge,
    "==": operator.eq,
}


def parse_version(text):
    return tuple(int(number) for number in re.findall(r"\d+", text))[:3]


def holds(condition, version):
    """Does the version meet a condition like ">=5.4 <6.1"?"""
    for part in condition.split():
        sign, wanted = re.match(r"(<=|>=|<|>|==)(.*)", part).groups()
        if not COMPARE[sign](version, parse_version(wanted)):
            return False
    return True


def read_config(path):
    """The options that are set, without CONFIG_ and quotes."""
    options = {}
    with open(path) as config:
        for line in config:
            match = re.match(r"CONFIG_(\w+)=(.*)", line.rstrip("\n"))
            if match:
                options[match[1]] = match[2].strip('"')
    return options


def satisfied(wanted, got):
    """got is None for an option that is not set."""
    if wanted == "n":
        return got in (None, "n")
    if wanted in ("y", "m"):
        return got in ("y", "m")
    if isinstance(wanted, list):
        return all(word in (got or "").split(",") for word in wanted)
    return got == wanted


def wanted_options(category, version):
    """(name, value) for each option the category asks of an arm64 kernel."""
    for condition, arches in category.items():
        if not holds(condition, version):
            continue
        for arch, options in arches.items():
            if arch == "all" or "aarch64" in arch.split():
                yield from options.items()


def main():
    rules_path, config_path, version, *categories = sys.argv[1:]
    with open(rules_path, "rb") as f:
        rules = tomllib.load(f)
    config = read_config(config_path)
    failed = False
    for name in categories:
        for option, wanted in wanted_options(rules[f"category:{name}"], parse_version(version)):
            got = config.get(option)
            if not satisfied(wanted, got):
                print(f"FAIL: CONFIG_{option} should be {wanted}, is {got}", file=sys.stderr)
                failed = True
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())

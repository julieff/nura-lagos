#!/usr/bin/env python3
"""Check a kernel config against categories of pmaports' kconfigcheck.toml.

Usage: check-kconfig.py <kconfigcheck.toml> <config> <version> <category>..."""
import re, sys, tomllib

def version(v):
    return tuple(int(n) for n in re.findall(r"\d+", v))[:3]

def holds(condition, ver):
    for part in condition.split():
        op, want = re.match(r"(<=|>=|<|>|==)(.*)", part).groups()
        a, b = ver, version(want)
        if not {"<": a < b, ">": a > b, "<=": a <= b, ">=": a >= b, "==": a == b}[op]:
            return False
    return True

def main():
    toml, config, ver, *categories = sys.argv[1:]
    with open(toml, "rb") as f:
        rules = tomllib.load(f)
    have = {}
    for line in open(config):
        m = re.match(r"CONFIG_(\w+)=(.*)", line.rstrip("\n"))
        if m:
            have[m[1]] = m[2].strip('"')
    bad = []
    for category in categories:
        for condition, arches in rules[f"category:{category}"].items():
            if not holds(condition, version(ver)):
                continue
            for arch, options in arches.items():
                if arch != "all" and "aarch64" not in arch.split():
                    continue
                for name, want in options.items():
                    got = have.get(name)
                    if want == "n":
                        ok = got in (None, "n")
                    elif want in ("y", "m"):
                        ok = got in ("y", "m")
                    elif isinstance(want, list):
                        ok = all(w in (got or "").split(",") for w in want)
                    else:
                        ok = got == want
                    if not ok:
                        bad.append(f"CONFIG_{name} should be {want}, is {got}")
    for line in bad:
        print(f"FAIL: {line}", file=sys.stderr)
    return 1 if bad else 0

if __name__ == "__main__":
    sys.exit(main())

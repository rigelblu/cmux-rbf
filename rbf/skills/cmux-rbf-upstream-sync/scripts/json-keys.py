#!/usr/bin/env python3
"""Read JSON on stdin; print each key path once, sorted. Lists show as `[]`.

usage: <cmd> --json | python3 json-keys.py
Used to compare the shape of a CLI verb's --json output between two builds.
"""
import json
import sys

paths = set()


def walk(node, path):
    if isinstance(node, dict):
        if not node:
            paths.add(path + "{}")
        for key, value in node.items():
            walk(value, f"{path}.{key}")
    elif isinstance(node, list):
        if not node:
            paths.add(path + "[]")
        for value in node:
            walk(value, path + "[]")
    else:
        paths.add(path or ".")


walk(json.load(sys.stdin), "")
print("\n".join(sorted(paths)))

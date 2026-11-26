#!/usr/bin/env python3
"""run-pi-functions.py <path to test_codex_feed_hooks.py> [--timeout SECONDS]

Scenario 46 of cm-142's brief. Run as (16_verification.md:673)
  cd $W && bash $SYNC_TOOLS/run-tests.sh env CMUX_CLI_BIN="$CLI_M" python3 $SYNC_TOOLS/run-pi-functions.py \
      tests/test_codex_feed_hooks.py | tail -1
The brief's rule, quoted: "the 26 Pi functions, called one by one, because the file's own `main()` stops early on a
Codex monitor check ... The tool imports that file from the tree it is given, resolves the CLI the module's own way
(`resolve_cmux_cli()`), calls every function whose name starts `test_pi_` or `test_legacy_pi_` with
`(cli_path, root)`, each with a fresh temporary `root`, prints one `PASS: <name>` or `FAIL: <name>: <error>` line per
function, and ends with `pi functions: <n>  passed: <p>  failed: <f>`. On `ee0dc596698f` the file defines 26 such
functions". Expected (16_verification.md:662): "the tool's last line reads `pi functions: 26  passed: 26  failed: 0`".

How: the file's own folder goes first on sys.path (the module imports `claude_teams_test_utils` beside it), the file
is loaded under its own module name, and `resolve_cmux_cli` is the one the module imported. Functions are called in
the order the file defines them. Each `root` is a fresh `tempfile.TemporaryDirectory(prefix="cmux-codex-feed-hooks-",
dir="/tmp")`, the same prefix and folder the file's `main()` uses.

Choices where the brief is silent (CONTROLS.md lists them):
  - a function that runs longer than --timeout seconds (default 120) is stopped with SIGALRM and reads FAIL, so one
    hang can't stall the batch; run-tests.sh's own bound still applies around the whole run
  - an exception is a FAIL whatever its type (AssertionError, RuntimeError from the module's own checks, SystemExit)
  - the module failing to import, `resolve_cmux_cli()` failing, or 0 functions found prints the last line with
    `failed:` counting that and exits 1, so it can't read as a pass
  - the error text is the exception's type and its first line
`--list` imports the file and prints the function names and `pi functions: <n>`, resolving and calling nothing: the
count check that needs no CLI.
Exit 0 only when every function passed and at least one ran.
"""
import argparse, importlib.util, os, signal, sys, tempfile, time, traceback
from pathlib import Path


class Timeout(Exception):
    pass


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("file"); ap.add_argument("--timeout", type=int, default=120)
    ap.add_argument("--list", action="store_true", help="import and list the functions; resolve and call nothing")
    a = ap.parse_args()
    path = os.path.abspath(a.file)
    sys.path.insert(0, os.path.dirname(path))
    name = os.path.splitext(os.path.basename(path))[0]
    try:
        spec = importlib.util.spec_from_file_location(name, path)
        mod = importlib.util.module_from_spec(spec)
        sys.modules[name] = mod
        spec.loader.exec_module(mod)
    except BaseException as e:
        print(f"FAIL: import {a.file}: {type(e).__name__}: {str(e).splitlines()[0] if str(e) else ''}")
        print("pi functions: 0  passed: 0  failed: 1")
        sys.exit(1)
    funcs = [(n, f) for n, f in vars(mod).items()
             if callable(f) and (n.startswith("test_pi_") or n.startswith("test_legacy_pi_"))
             and getattr(f, "__module__", None) == name]
    funcs.sort(key=lambda nf: nf[1].__code__.co_firstlineno)
    if a.list:
        for n, _f in funcs:
            print(n)
        print(f"pi functions: {len(funcs)}")
        sys.exit(0 if funcs else 1)
    try:
        cli_path = mod.resolve_cmux_cli()
    except BaseException as e:
        print(f"FAIL: resolve_cmux_cli: {type(e).__name__}: {str(e).splitlines()[0] if str(e) else ''}")
        print(f"pi functions: {len(funcs)}  passed: 0  failed: {len(funcs) or 1}")
        sys.exit(1)

    def on_alarm(signum, frame):
        raise Timeout(f"no result within {a.timeout} s")

    signal.signal(signal.SIGALRM, on_alarm)
    passed = failed = 0
    for n, f in funcs:
        t0 = time.time()
        with tempfile.TemporaryDirectory(prefix="cmux-codex-feed-hooks-", dir="/tmp") as td:
            signal.alarm(a.timeout)
            try:
                f(cli_path, Path(td))
                signal.alarm(0)
                print(f"PASS: {n}", flush=True)
                passed += 1
            except BaseException as e:
                signal.alarm(0)
                if isinstance(e, KeyboardInterrupt):
                    raise
                msg = str(e).splitlines()[0] if str(e) else ""
                print(f"FAIL: {n}: {type(e).__name__}: {msg}", flush=True)
                if os.environ.get("RUN_PI_TRACEBACK"):
                    traceback.print_exc()
                failed += 1
        if os.environ.get("RUN_PI_TIMES"):
            print(f"  {n}: {time.time() - t0:.1f} s", file=sys.stderr)
    if not funcs:
        print("FAIL: no test_pi_ or test_legacy_pi_ function found")
        print("pi functions: 0  passed: 0  failed: 1")
        sys.exit(1)
    print(f"pi functions: {len(funcs)}  passed: {passed}  failed: {failed}")
    sys.exit(0 if failed == 0 else 1)


if __name__ == "__main__":
    main()

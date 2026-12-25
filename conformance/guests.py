#!/usr/bin/env python3
"""Builds components from the Crystal programs in `guests`, and runs them.

- The specs of the bindings for hosts, which otherwise use guests written in Rust,
  have to pass with `caller` and `implementer` written in Crystal.
- `driver` passes edge values of every type to a `caller`, which passes them on to
  an `implementer`, and compares what comes back. The composed component runs in
  wasmtime, with each combination of guests in Crystal and in Rust, and in awsm.

Every component has to be valid for `wasm-tools`. This is done with and without
optimizations. Any failure fails the run. Needs crystal, wasm-ld, and
`wasm-tools` on PATH (or WASM_TOOLS); everything else is fetched.
"""
import argparse
import concurrent.futures as futures
import itertools
import os
import re
import shutil
import subprocess
import sys
import time

import corpus
from toolchain import Toolchain, wasmtime

HERE = os.path.dirname(os.path.abspath(__file__))
KINDS = os.path.join(corpus.SHARD, "spec", "guests", "wit")
RUST = os.path.join(corpus.SHARD, "spec", "guests")
WORLDS = {"caller": KINDS, "implementer": KINDS, "driver": os.path.join(HERE, "guests", "wit"), "environment": os.path.join(HERE, "guests", "wit")}
# Proposals that wasmtime does not enable by itself.
FEATURES = ["async", "map", "error-context", "fixed-length-lists", "accessors"]
# What `driver` returns: the number of its checks and no failures.
CHECKS = 38
# Programs that this needs.
SOURCES = {"bindgen": "../src/cli.cr", "compose": "compose.cr", "guests_spec": "guests_spec.cr"}
MODES = {"debug": [], "release": ["--release"]}


def run(command, **options):
    """Returns the output of a command. Raises with it if the command fails."""
    result = subprocess.run(command, capture_output=True, text=True, timeout=600, **options)
    if result.returncode != 0:
        raise RuntimeError(f"{os.path.basename(command[0])} {' '.join(command[1:3])}…: {(result.stdout + result.stderr)[-4000:]}")
    return result.stdout


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("awsm", help="the program of awsm-cli")
    parser.add_argument("--work", default=os.path.join(HERE, ".work"), help="where inputs are kept")
    parser.add_argument("--jobs", type=int, default=min(6, os.cpu_count() or 1), help="compilers to run at once")
    options = parser.parse_args()
    tools = os.environ.get("WASM_TOOLS", "wasm-tools")
    work = os.path.abspath(options.work)
    output = os.path.join(work, "components")
    shutil.rmtree(output, ignore_errors=True)
    os.makedirs(output)
    start = time.time()
    environment = corpus.environment(work)
    toolchain = Toolchain(work, options.awsm, environment)

    def program(name):
        path = os.path.join(output, name)
        run(["crystal", "build", os.path.join(HERE, SOURCES[name]), "-o", path], cwd=corpus.SHARD, env={**environment, "CRYSTAL_CACHE_DIR": os.path.join(work, f"cache-{name}")})
        return path

    def generate(item):
        world, package = item
        path = os.path.join(output, "generated", f"{world}.cr")
        dependencies = [f"--dependency={KINDS}"] if package != KINDS else []
        run([bindgen, "--guest", f"--world={world}", f"--output={path}", *dependencies, package])

    def build(item):
        world, mode = item
        target = os.path.join(output, mode, f"{world}.wasm")
        error = toolchain.build(os.path.join(output, f"{world}.cr"), target, os.path.join(work, f"cache-{world}-{mode}"), *MODES[mode])
        if error:
            raise RuntimeError(f"{world} ({mode}) {error}")
        run([tools, "validate", "--features", "all", target])

    with futures.ThreadPoolExecutor(options.jobs) as pool:
        programs = {name: pool.submit(program, name) for name in SOURCES}
        bindgen = programs["bindgen"].result()
        os.makedirs(os.path.join(output, "generated"))
        list(map(generate, WORLDS.items()))
        for world in WORLDS:
            shutil.copy(os.path.join(HERE, "guests", f"{world}.cr"), output)
        for mode in MODES:
            os.makedirs(os.path.join(output, mode))
        list(pool.map(build, itertools.product(WORLDS, MODES)))
        compose, specs = programs["compose"].result(), programs["guests_spec"].result()
    print(f"built {len(WORLDS) * len(MODES)} components ({time.time() - start:.0f} s)", flush=True)

    failures = []
    engine = [wasmtime(work), "run", "-W", ",".join(f"component-model-{name}" for name in FEATURES), "--invoke", "check()"]
    for mode in MODES:
        directory = os.path.join(output, mode)
        for caller, implementer in itertools.product((directory, RUST), repeat=2):
            label = f"{mode}: {'Rust' if caller == RUST else 'Crystal'} caller, {'Rust' if implementer == RUST else 'Crystal'} implementer"
            composed = os.path.join(directory, "composed.wasm" if RUST not in (caller, implementer) else "mixed.wasm")
            run([compose, composed, *(os.path.join(at, f"{world}.wasm") for at, world in ((directory, "driver"), (caller, "caller"), (implementer, "implementer"), (directory, "environment")))])
            run([tools, "validate", "--features", "all", composed])
            result = subprocess.run([*engine, composed], capture_output=True, text=True, timeout=60)
            print(f"wasmtime, {label}: {result.stdout.strip()}")
            if result.returncode != 0 or result.stdout.strip() != f"({CHECKS}, [])":
                failures.append(f"wasmtime, {label}: {result.stdout}{result.stderr[-3000:]}")
        result = subprocess.run([specs], capture_output=True, text=True, timeout=120, env={**os.environ, "AWSM_GUESTS": directory, "CHECKS": str(CHECKS)})
        summary = re.search(r"\d+ examples, .*", result.stdout)
        print(f"awsm, {mode}: {summary and summary[0]}")
        if result.returncode != 0 or not summary:
            failures.append(f"awsm, {mode}: {result.stdout[-4000:]}{result.stderr[-2000:]}")
    for failure in failures:
        print(failure)
    print(f"{len(failures)} failures ({time.time() - start:.0f} s)")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()

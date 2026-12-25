#!/usr/bin/env python3
"""Builds components from the Crystal programs in `guests`, and runs them.

- The specs of the bindings for hosts, which otherwise use guests written in Rust,
  have to pass with `caller` and `implementer` written in Crystal.
- `driver` passes edge values of every type to a `caller`, which passes them on to
  an `implementer`, and compares what comes back. The composed component runs in
  wasmtime, with each combination of guests in Crystal and in Rust, and in awsm.
- `boss` calls functions of `worker`, several at once, which use fibers, exceptions,
  and a lot of memory. `late` and `impatient`, in WAT, read arguments late and cancel
  calls. The composed component runs in both, too.
- `memory` reads objects that only unusual addresses refer to while garbage is collected,
  and needs more memory than there is unless that happens. `garbage` checks that nothing
  stays because something looks like a reference to it. `system` checks pipes, signals,
  what happens instead of starting processes, and procs that stand in for others. All run
  in wasmtime.
- Only programs that use sockets may import `wasi:sockets`, which `network.py` tests.

Every component has to be valid for `wasm-tools`. This is done with and without
optimizations. Any failure fails the run. Needs crystal and `wasm-tools` on PATH (or WASM_TOOLS); everything else is fetched.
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
WORLDS = {"caller": KINDS, "implementer": KINDS, "driver": os.path.join(HERE, "guests", "wit"), "environment": os.path.join(HERE, "guests", "wit"),
          "boss": os.path.join(HERE, "guests", "wit"), "worker": os.path.join(HERE, "guests", "wit")}
# Proposals that wasmtime does not enable by itself.
FEATURES = ["async", "map", "error-context", "fixed-length-lists", "accessors"]
# What `driver` and `boss` return: the number of their checks and no failures.
CHECKS = 39
CREW_CHECKS = 22
# Programs without a world of their own, how many bytes they get, and what they print.
PROGRAMS = {"system": (80_000_000, "failures: 0\n"), "memory": (80_000_000, "wrong: 0\nkept: 30688890, 909090\n"), "garbage": (80_000_000, "failures: 0\n")}
# Programs that this needs.
SOURCES = {"bindgen": "../src/main.cr", "compose": "compose.cr", "guests_spec": "guests_spec.cr"}
MODES = {"debug": [], "release": ["--release"]}
# Components for `boss` that do what no Crystal program does.
WRITTEN = ["late", "impatient"]


def run(command, **options):
    """Returns the output of a command. Raises with it if the command fails."""
    result = subprocess.run(command, capture_output=True, text=True, timeout=600, **options)
    if result.returncode != 0:
        raise RuntimeError(f"{os.path.basename(command[0])} {' '.join(command[1:3])}…: {(result.stdout + result.stderr)[-4000:]}")
    return result.stdout


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--work", default=os.path.join(HERE, ".work"), help="where inputs are kept")
    parser.add_argument("--jobs", type=int, default=min(6, os.cpu_count() or 1), help="compilers to run at once")
    parser.add_argument("--mode", choices=MODES, help="only build this way, instead of with and without optimizations")
    options = parser.parse_args()
    modes = [options.mode] if options.mode else list(MODES)
    tools = os.environ.get("WASM_TOOLS", "wasm-tools")
    work = os.path.abspath(options.work)
    output = os.path.join(work, "components")
    shutil.rmtree(output, ignore_errors=True)
    os.makedirs(output)
    start = time.time()
    environment = corpus.environment(work)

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
        if "wasi:sockets" in run([tools, "component", "wit", target]):
            raise RuntimeError(f"{world} ({mode}) imports sockets that it does not use")

    with futures.ThreadPoolExecutor(options.jobs) as pool:
        programs = {name: pool.submit(program, name) for name in SOURCES}
        bindgen = programs["bindgen"].result()
        toolchain = Toolchain(work, bindgen, environment)
        os.makedirs(os.path.join(output, "generated"))
        list(map(generate, WORLDS.items()))
        for world in [*WORLDS, *PROGRAMS]:
            shutil.copy(os.path.join(HERE, "guests", f"{world}.cr"), output)
        for name in WRITTEN:
            run([tools, "parse", os.path.join(HERE, "guests", f"{name}.wat"), "-o", os.path.join(output, f"{name}.wasm")])
        for mode in modes:
            os.makedirs(os.path.join(output, mode))
        list(pool.map(build, itertools.product([*WORLDS, *PROGRAMS], modes)))
        compose, specs = programs["compose"].result(), programs["guests_spec"].result()
    print(f"built {(len(WORLDS) + len(PROGRAMS)) * len(modes)} components ({time.time() - start:.0f} s)", flush=True)

    failures = []
    engine = [wasmtime(work), "run", "-W", ",".join(f"component-model-{name}" for name in FEATURES), "--invoke", "check()"]

    def check(label, composed, count):
        run([tools, "validate", "--features", "all", composed])
        result = subprocess.run([*engine, composed], capture_output=True, text=True, timeout=60)
        print(f"wasmtime, {label}: {result.stdout.strip()}")
        if result.returncode != 0 or result.stdout.strip() != f"({count}, [])":
            failures.append(f"wasmtime, {label}: {result.stdout}{result.stderr[-3000:]}")

    for mode in modes:
        directory = os.path.join(output, mode)
        for caller, implementer in itertools.product((directory, RUST), repeat=2):
            label = f"{mode}: {'Rust' if caller == RUST else 'Crystal'} caller, {'Rust' if implementer == RUST else 'Crystal'} implementer"
            composed = os.path.join(directory, "composed.wasm" if RUST not in (caller, implementer) else "mixed.wasm")
            run([compose, composed, *(os.path.join(at, f"{world}.wasm") for at, world in ((directory, "driver"), (caller, "caller"), (implementer, "implementer"), (directory, "environment")))])
            check(label, composed, CHECKS)
        crew = os.path.join(directory, "crew.wasm")
        run([compose, crew, os.path.join(directory, "boss.wasm"), *(os.path.join(output, f"{name}.wasm") for name in WRITTEN),
             *(os.path.join(directory, f"{world}.wasm") for world in ("worker", "environment", "implementer"))])
        check(f"{mode}: fibers", crew, CREW_CHECKS)
        for name, (memory, expected) in PROGRAMS.items():
            limited = [wasmtime(work), "run", "-W", f"exceptions,max-memory-size={memory}", os.path.join(directory, f"{name}.wasm")]
            result = subprocess.run(limited, capture_output=True, text=True, timeout=120)
            print(f"wasmtime, {mode}: {name}: {' '.join(result.stdout.split())}")
            if result.returncode != 0 or result.stdout != expected:
                failures.append(f"wasmtime, {mode}: {name}: {result.stdout}{result.stderr[-3000:]}")
        result = subprocess.run([specs], capture_output=True, text=True, timeout=120, env={**os.environ, "AWSM_GUESTS": directory, "CHECKS": str(CHECKS), "CREW_CHECKS": str(CREW_CHECKS)})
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

#!/usr/bin/env python3
"""Generates bindings for guests from real WIT packages and compiles them.

The packages are the same as for hosts, see run.py. For each world:

- awsm-bindgen generates bindings, which `crystal tool format` must agree with.
- They are compiled to WebAssembly with a program that implements all exports and
  uses everything else. See guest_driver.cr.
- `awsm component-new` makes a component, which `wasm-tools` has to find valid.
  Its exports are those of the world, and its imports those of the world and of
  WASI, which the standard library of Crystal uses.

Any failure fails the run. Needs git, crystal, wasm-ld, and `wasm-tools` on PATH
(or WASM_TOOLS). All inputs are pinned.
"""
import argparse
import concurrent.futures as futures
import json
import os
import queue
import shutil
import subprocess
import sys
import time

import corpus
from toolchain import Toolchain

HERE = os.path.dirname(os.path.abspath(__file__))


def qualified(item, types):
    """The full name of an interface or world."""
    name, _, version = types["packages"][item["package"]]["name"].partition("@")
    return f"{name}/{item['name']}" + (f"@{version}" if version else "")


def names(tools, path, world=None):
    """The names of what a component, or a world by its full name, imports and exports."""
    result = subprocess.run([tools, "component", "wit", "--json", "--all-features", path], capture_output=True, text=True, timeout=60)
    if result.returncode != 0:
        raise ValueError(result.stderr)
    types = json.loads(result.stdout)
    found = next(item for item in types["worlds"] if world in (None, qualified(item, types)))
    sides = []
    for side in ("imports", "exports"):
        keys = set()
        for key, item in found[side].items():
            if "interface" in item and key.startswith("interface-"):
                key = qualified(types["interfaces"][item["interface"]["id"]], types)
            if "type" not in item:
                keys.add(key)
        sides.append(keys)
    return sides


def check(tools, toolchain, output, path, module, cache):
    """Compiles the bindings of a world. Returns what went wrong."""
    source = os.path.join(output, f"use_{module}.cr")
    with open(source, "w") as file:
        file.write(f'require "./{module}"\nrequire "{os.path.relpath(HERE, output)}/guest_driver"\ndrive({module})\n')
    component = os.path.join(output, module + ".wasm")
    error = toolchain.build(source, component, cache)
    if error:
        return error
    result = subprocess.run([tools, "validate", "--features", "all", component], capture_output=True, text=True, timeout=60)
    if result.returncode != 0:
        return f"is invalid: {result.stderr}"
    imports, exports = names(tools, component)
    with open(os.path.join(output, module + ".cr")) as file:
        world = file.readline().split("`")[1]
    world_imports, world_exports = names(tools, path, world)
    other = {name for name in imports - world_imports if not name.startswith("wasi:")}
    if other or exports != world_exports:
        return f"has the imports {sorted(other)} and exports {sorted(exports)} instead of {sorted(world_exports)}"
    os.remove(component)
    return None


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("generate", help="generate.cr, compiled")
    parser.add_argument("awsm", help="the program of awsm-cli")
    parser.add_argument("--work", default=os.path.join(HERE, ".work"), help="where inputs are kept")
    parser.add_argument("--only", default="", help="check only packages whose name contains this")
    parser.add_argument("--part", default="1/1", help="check only a part of the worlds, such as 2/4")
    parser.add_argument("--jobs", type=int, default=min(6, os.cpu_count() or 1), help="compilers to run at once")
    options = parser.parse_args()
    tools = os.environ.get("WASM_TOOLS", "wasm-tools")
    work = os.path.abspath(options.work)
    part, parts = map(int, options.part.split("/"))
    output = os.path.join(work, f"guests{part}")
    shutil.rmtree(output, ignore_errors=True)
    os.makedirs(output)
    start = time.time()

    cases = {name: path for name, path in corpus.packages(work).items() if options.only in name}
    worlds, failures = corpus.generate(options.generate, cases, output, "guest")
    print(f"{len(cases)} packages with {len(worlds)} worlds ({time.time() - start:.0f} s)", flush=True)
    formatted = subprocess.run(["crystal", "tool", "format", "--check", output], capture_output=True, text=True)
    if formatted.returncode != 0:
        failures.append(f"`crystal tool format` changes generated code:\n{formatted.stderr[-2000:]}")

    toolchain = Toolchain(work, options.awsm, corpus.environment(work))
    caches = queue.SimpleQueue()
    for index in range(options.jobs):
        caches.put(os.path.join(work, f"cache-guests{part}-{index}"))

    def run(item):
        name, _, module = item
        cache = caches.get()
        try:
            return check(tools, toolchain, output, cases[name], module, cache)
        except (subprocess.TimeoutExpired, ValueError, StopIteration) as error:
            return repr(error)
        finally:
            caches.put(cache)

    chosen = worlds[part - 1::parts]
    with futures.ThreadPoolExecutor(options.jobs) as pool:
        for (name, world, module), error in zip(chosen, pool.map(run, chosen)):
            if error:
                failures.append(f"{name} {world} ({module}) {error}")
    print(f"built {len(chosen)} components, {len(failures)} failures ({time.time() - start:.0f} s)")
    for failure in failures:
        print(failure)
    sys.exit(1 if failures or not chosen else 0)


if __name__ == "__main__":
    main()

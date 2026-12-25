#!/usr/bin/env python3
"""Generates bindings for real WIT packages, compiles them and links them.

The packages are the ones that wit-bindgen tests its code generators with, those
of its run-time tests, and the interfaces of WASI 0.2 and 0.3. For each world:

- awsm-bindgen generates bindings, which `crystal tool format` must agree with.
- They are compiled together with code that implements all imports and calls all
  exports, so that the compiler checks every method. See driver.cr.
- `wasm-tools` makes a component with the imports and exports of the world. It is
  instantiated with the bindings, which compares every type.

Any failure fails the run. Needs git, crystal, and `wasm-tools` on PATH (or
WASM_TOOLS). All inputs are pinned. The shard must be found as `awsm-bindgen`,
which this takes care of by a directory on CRYSTAL_PATH.
"""
import argparse
import concurrent.futures as futures
import os
import shutil
import subprocess
import sys
import time

import corpus

HERE = os.path.dirname(os.path.abspath(__file__))


def component(tools, path, world, target):
    """Makes a component for the world. Returns an error message, if any."""
    embedded = target + ".embedded"
    for command in ([tools, "component", "embed", "--dummy", "--all-features", "-w", "%" + world, path, "-o", embedded],
                    [tools, "component", "new", embedded, "-o", target]):
        result = subprocess.run(command, capture_output=True, text=True)
        if result.returncode != 0:
            return " ".join(result.stderr.split())
    return None


def batch(output, environment, index, worlds):
    """Compiles and runs the bindings of some worlds. Returns what went wrong."""
    source = os.path.join(output, f"batch{index}.cr")
    with open(source, "w") as file:
        file.write(f'require "{os.path.relpath(HERE, output)}/driver"\n')
        for name, world, module in worlds:
            file.write(f'require "./{module}"\n')
        for name, world, module in worlds:
            file.write(f'drive({module}, "{name} {world}", "{output}/{module}.wasm")\n')
    program = os.path.join(output, f"batch{index}")
    environment = {**environment, "CRYSTAL_CACHE_DIR": os.path.join(output, "..", f"cache{index}")}
    build = subprocess.run(["crystal", "build", "--error-trace", source, "-o", program], capture_output=True, text=True, env=environment)
    if build.returncode != 0:
        return f"batch {index} does not compile:\n{build.stdout[-6000:]}{build.stderr[-6000:]}"
    run = subprocess.run([program], capture_output=True, text=True, timeout=300)
    return run.stdout + run.stderr if run.returncode != 0 else ""


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("generate", help="generate.cr, compiled")
    parser.add_argument("--work", default=os.path.join(HERE, ".work"), help="where inputs are kept")
    parser.add_argument("--only", default="", help="check only packages whose name contains this")
    parser.add_argument("--jobs", type=int, default=min(6, os.cpu_count() or 1), help="compilers to run at once")
    options = parser.parse_args()
    tools = os.environ.get("WASM_TOOLS", "wasm-tools")
    work = os.path.abspath(options.work)
    output = os.path.join(work, "bindings")
    shutil.rmtree(output, ignore_errors=True)
    os.makedirs(output)
    start = time.time()

    cases = {name: path for name, path in corpus.packages(work).items() if options.only in name}
    worlds, failures = corpus.generate(options.generate, cases, output)
    print(f"{len(cases)} packages with {len(worlds)} worlds ({time.time() - start:.0f} s)", flush=True)

    environment = corpus.environment(work)
    with futures.ThreadPoolExecutor(options.jobs) as pool:
        made = pool.map(lambda item: component(tools, cases[item[0]], item[1], os.path.join(output, item[2] + ".wasm")), worlds)
        failures += [f"{name} {world}: wasm-tools cannot make a component: {error}" for (name, world, _), error in zip(worlds, made) if error]
        print(f"made components ({time.time() - start:.0f} s)", flush=True)
        formatted = pool.submit(subprocess.run, ["crystal", "tool", "format", "--check", output], capture_output=True, text=True)
        batches = [worlds[index::options.jobs] for index in range(options.jobs)]
        results = pool.map(lambda item: batch(output, environment, *item), [(index, items) for index, items in enumerate(batches) if items])
        failures += [result for result in results if result]
        if formatted.result().returncode != 0:
            failures.append(f"`crystal tool format` changes generated code:\n{formatted.result().stderr[-2000:]}")
    print(f"compiled, linked and instantiated ({time.time() - start:.0f} s)")
    for failure in failures:
        print(failure)
    sys.exit(1 if failures or not worlds else 0)


if __name__ == "__main__":
    main()

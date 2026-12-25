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
import io
import os
import shutil
import subprocess
import sys
import tarfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
SHARD = os.path.dirname(HERE)
BINDGEN = ("https://github.com/bytecodealliance/wit-bindgen.git", "ca4140d3b8d0c4f981be9eb01f620115446cc0bc")  # v0.64.1
# Submodules of wit-bindgen in tests/codegen.
SUBMODULES = {
    "wasi-cli": "6ae82617096e83e6606047736e84ac397b788631",
    "wasi-clocks": "8d875dfb5fbdcc28f450d9003ea87591ee372f4e",
    "wasi-filesystem": "e79b05803e9ffd3b0cfdc0a8af20ac743abbe36a",
    "wasi-http": "a81c61fc584278f801393b22289840a439e51f50",
    "wasi-io": "324be895965666805cb1c622ed4f071b9e3cbd65",
}
WASI_URL = "https://github.com/WebAssembly/WASI.git"
WASI_REFS = {
    "wasi-0.2.12": "281ba75fafcd50961ef55f9e52747afcc9b71ede",
    "wasi-0.3.3": "b21c0a17b777e13af68e2a34dd4e3b4ec4523b3e",
}


def checkout(work, name, url, ref):
    """Extracts the WIT files of a commit and returns their directory."""
    target = os.path.join(work, "sources", f"{name}-{ref[:10]}")
    if os.path.isdir(target):
        return target
    repository = target + ".git"
    subprocess.run(["git", "init", "-q", "--bare", repository], check=True)
    subprocess.run(["git", "-C", repository, "fetch", "-q", "--depth", "1", url, ref], check=True)
    archive = subprocess.run(["git", "-C", repository, "archive", ref], check=True, capture_output=True).stdout
    partial = target + ".partial"
    shutil.rmtree(partial, ignore_errors=True)
    with tarfile.open(fileobj=io.BytesIO(archive)) as tar:
        tar.extractall(partial, [member for member in tar if member.name.endswith(".wit")], filter="data")
    os.rename(partial, target)
    return target


def packages(work):
    """Returns the paths of all packages by name."""
    sources = {"wit-bindgen": BINDGEN, **{name: (f"https://github.com/WebAssembly/{name}.git", ref) for name, ref in SUBMODULES.items()},
               **{name: (WASI_URL, ref) for name, ref in WASI_REFS.items()}}
    with futures.ThreadPoolExecutor(6) as pool:
        fetched = dict(zip(sources, pool.map(lambda name: checkout(work, name, *sources[name]), sources)))
    cases = {}
    corpus = os.path.join(fetched["wit-bindgen"], "tests", "codegen")
    for name in sorted(os.listdir(corpus)):
        path = os.path.join(corpus, name)
        cases[f"codegen/{name}"] = path if name.endswith(".wit") else os.path.join(path, "wit")
    for name in SUBMODULES:
        cases[f"codegen/{name}"] = os.path.join(fetched[name], "wit")
    runtime = os.path.join(fetched["wit-bindgen"], "tests", "runtime")
    for directory, _, names in sorted(os.walk(runtime)):
        if "test.wit" in names:
            path = directory if os.path.isdir(os.path.join(directory, "deps")) else os.path.join(directory, "test.wit")
            cases[f"runtime/{os.path.relpath(directory, runtime)}"] = path
    for name in WASI_REFS:
        proposals = os.path.join(fetched[name], "proposals")
        for package in sorted(os.listdir(proposals)):
            if os.path.isdir(os.path.join(proposals, package, "wit")):
                cases[f"{name}/{package}"] = assemble(work, name, proposals, package)
    return cases


def assemble(work, release, proposals, package):
    """Gives a package of a WASI release a directory with all others in `deps`."""
    target = os.path.join(work, "packages", release, package)
    if not os.path.isdir(target):
        partial = target + ".partial"
        shutil.rmtree(partial, ignore_errors=True)
        shutil.copytree(os.path.join(proposals, package, "wit"), partial, ignore=shutil.ignore_patterns("deps"))
        for other in os.listdir(proposals):
            source = os.path.join(proposals, other, "wit")
            if other != package and os.path.isdir(source):
                shutil.copytree(source, os.path.join(partial, "deps", other), ignore=shutil.ignore_patterns("deps"))
        os.rename(partial, target)
    return target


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

    cases = {name: path for name, path in packages(work).items() if options.only in name}
    lines = "".join(f"{name}\t{path}\n" for name, path in cases.items())
    generated = subprocess.run([os.path.abspath(options.generate), output], input=lines, capture_output=True, text=True, timeout=300)
    failures = [generated.stderr] if generated.returncode != 0 else []
    worlds = []
    for line in generated.stdout.splitlines():
        fields = line.split("\t")
        if len(fields) == 3:
            worlds.append(fields)
        else:
            failures.append(f"{fields[0]}: {fields[1]}")
    print(f"{len(cases)} packages with {len(worlds)} worlds ({time.time() - start:.0f} s)", flush=True)

    # A directory by the name of the shard, for `require "awsm-bindgen/bindings"`.
    library = os.path.join(work, "lib")
    os.makedirs(os.path.join(library, "awsm-bindgen"), exist_ok=True)
    link = os.path.join(library, "awsm-bindgen", "src")
    if not os.path.islink(link):
        os.symlink(os.path.join(SHARD, "src"), link)
    path = subprocess.run(["crystal", "env", "CRYSTAL_PATH"], check=True, capture_output=True, text=True).stdout.strip()
    path = os.pathsep.join(os.path.join(SHARD, "lib") if part == "lib" else part for part in path.split(os.pathsep))
    environment = {**os.environ, "CRYSTAL_PATH": library + os.pathsep + path}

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


main()

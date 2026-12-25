"""The WIT packages that the bindings are checked with, by pinned commits."""
import concurrent.futures as futures
import io
import os
import shutil
import subprocess
import tarfile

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


def generate(program, cases, output, *arguments):
    """Generates bindings for all worlds of the packages with generate.cr, which
    is given compiled. Returns lists of (package, world, module) and errors."""
    lines = "".join(f"{name}\t{path}\n" for name, path in cases.items())
    generated = subprocess.run([os.path.abspath(program), output, *arguments], input=lines, capture_output=True, text=True, timeout=300)
    failures = [generated.stderr] if generated.returncode != 0 else []
    worlds = []
    for line in generated.stdout.splitlines():
        fields = line.split("\t")
        if len(fields) == 3:
            worlds.append(fields)
        else:
            failures.append(f"{fields[0]}: {fields[1]}")
    return worlds, failures


def environment(work):
    """The environment in which Crystal finds this shard as `awsm-bindgen`."""
    library = os.path.join(work, "lib")
    os.makedirs(os.path.join(library, "awsm-bindgen"), exist_ok=True)
    link = os.path.join(library, "awsm-bindgen", "src")
    if not os.path.islink(link):
        os.symlink(os.path.join(SHARD, "src"), link)
    path = subprocess.run(["crystal", "env", "CRYSTAL_PATH"], check=True, capture_output=True, text=True).stdout.strip()
    path = os.pathsep.join(os.path.join(SHARD, "lib") if part == "lib" else part for part in path.split(os.pathsep))
    return {**os.environ, "CRYSTAL_PATH": library + os.pathsep + path}

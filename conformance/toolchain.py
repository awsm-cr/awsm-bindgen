"""What it takes to compile Crystal to components, by pinned releases.

Crystal has neither a C library nor a linker for WebAssembly. Both come from the
WASI SDK. The `wasm-ld` of distributions can be too old for the library.
"""
import hashlib
import os
import platform
import shutil
import subprocess
import tarfile
import time
import urllib.request

SDK = "https://github.com/WebAssembly/wasi-sdk/releases/download/wasi-sdk-35/"
WASMTIME = "https://github.com/bytecodealliance/wasmtime/releases/download/v52.0.1/"
ADAPTER = (WASMTIME + "wasi_snapshot_preview1.reactor.wasm", "9032d5cc47f31ddeeba5bea0ec40586e2757ff80a04c3e4f6deca95f7b93d57f")
# Names and hashes of the WASI SDK and of wasmtime by system and architecture.
SYSTEMS = {
    ("Linux", "x86_64"): (
        ("wasi-sdk-35.0-x86_64-linux", "92848e3c1e3ba924d88489232ab916af7e7ff143ae9dd5f0e437ee0ba4e88d72"),
        ("wasmtime-v52.0.1-x86_64-linux", "d9ba28a44c5eef07c6ca9290264433087895a601aef48ba7ea37d92922fdca9b"),
    ),
    ("Linux", "aarch64"): (
        ("wasi-sdk-35.0-arm64-linux", "9f80f1cf1a9fcbcd205a9ac1f0a73b3e979b1f21a91838969429a4fd6401c76d"),
        ("wasmtime-v52.0.1-aarch64-linux", "58149ae79333e859908004dfeeac34648bf47b69a82e255a7971693365f829ca"),
    ),
    ("Darwin", "arm64"): (
        ("wasi-sdk-35.0-arm64-macos", "257b6c4cf1fa06006418c59e7c53a5ccf7d7020a8f18698ddef5550c17db3109"),
        ("wasmtime-v52.0.1-aarch64-macos", "3b4db97627b6f58737f9fda994a861a49a38044382eaf357625233361fa57ef3"),
    ),
}


def download(url, path, attempts=4):
    """Downloads a file. Networks fail at times, so this tries again."""
    for attempt in range(1, attempts + 1):
        try:
            with urllib.request.urlopen(url, timeout=120) as response, open(path, "wb") as file:
                shutil.copyfileobj(response, file)
            return
        except OSError as error:
            if attempt == attempts:
                raise
            print(f"{url}: {error}, trying again", flush=True)
            time.sleep(5 * attempt)


def fetch(work, name, url, digest):
    """Returns the path of a file, or of the only directory in an archive."""
    target = os.path.join(work, "toolchain", f"{name}-{digest[:10]}")
    if not os.path.exists(target):
        partial = target + ".partial"
        shutil.rmtree(partial, ignore_errors=True)
        os.makedirs(partial)
        path = os.path.join(partial, os.path.basename(url))
        download(url, path)
        with open(path, "rb") as file:
            actual = hashlib.file_digest(file, "sha256").hexdigest()
        if actual != digest:
            raise SystemExit(f"{url} has the hash {actual} instead of {digest}")
        if ".tar." in path:
            with tarfile.open(path) as archive:
                archive.extractall(partial, filter="data")
            os.remove(path)
        os.rename(partial, target)
    return os.path.join(target, os.listdir(target)[0])


def system():
    return SYSTEMS[platform.system(), platform.machine()]


def sdk(work):
    """Returns the directory of the WASI SDK."""
    name, digest = system()[0]
    return fetch(work, "sdk", f"{SDK}{name}.tar.gz", digest)


def adapter(work):
    """Returns the path of the adapter for the version of WASI that Crystal uses."""
    return fetch(work, "adapter", *ADAPTER)


def wasmtime(work):
    """Returns the path of the program."""
    name, digest = system()[1]
    return os.path.join(fetch(work, "wasmtime", f"{WASMTIME}{name}.tar.xz", digest), "wasmtime")


class Toolchain:
    """Compiles programs with the environment for Crystal, and makes components of
    them with `awsm component-new`."""

    def __init__(self, work, awsm, environment):
        directory = sdk(work)
        self.awsm = os.path.abspath(awsm)
        self.adapter = adapter(work)
        self.environment = {**environment, "PATH": os.path.join(directory, "bin") + os.pathsep + environment["PATH"]}
        library = os.path.join(directory, "share", "wasi-sysroot", "lib", "wasm32-wasip1")
        builtins = os.path.join(directory, "lib", "clang", "23", "lib", "wasm32-unknown-wasip1", "libclang_rt.builtins.a")
        self.link = f"-L'{library}' '{builtins}' -z stack-size=1048576 --stack-first"

    def build(self, source, target, cache, *flags):
        """Makes the component `target`. Returns an error message, if any."""
        core = target + ".core"
        compile = ["crystal", "build", source, "-o", core, "--target", "wasm32-unknown-wasi", "-Dwithout_mt", "--error-trace", "--link-flags", self.link, *flags]
        result = subprocess.run(compile, capture_output=True, text=True, timeout=600, env={**self.environment, "CRYSTAL_CACHE_DIR": cache})
        # The linker only warns about functions whose types do not match.
        if result.returncode != 0 or "warning: function signature mismatch" in result.stderr:
            return f"does not compile:\n{result.stdout[-3000:]}{result.stderr[-3000:]}"
        # Crystal adds an extension of its own.
        core = core if os.path.exists(core) else core + ".wasm"
        component = [self.awsm, "component-new", core, f"--adapt=wasi_snapshot_preview1={self.adapter}", "-o", target]
        result = subprocess.run(component, capture_output=True, text=True, timeout=120)
        os.remove(core)
        return f"is no component: {result.stderr}" if result.returncode != 0 else None

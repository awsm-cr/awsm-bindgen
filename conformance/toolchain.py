"""Compiles components with `awsm-bindgen build`, and fetches wasmtime to run them."""
import hashlib
import os
import platform
import shutil
import subprocess
import tarfile
import time
import urllib.request

WASMTIME = "https://github.com/bytecodealliance/wasmtime/releases/download/v52.0.1/"
# Names and hashes of wasmtime by system and architecture.
SYSTEMS = {
    ("Linux", "x86_64"): ("wasmtime-v52.0.1-x86_64-linux", "d9ba28a44c5eef07c6ca9290264433087895a601aef48ba7ea37d92922fdca9b"),
    ("Linux", "aarch64"): ("wasmtime-v52.0.1-aarch64-linux", "58149ae79333e859908004dfeeac34648bf47b69a82e255a7971693365f829ca"),
    ("Darwin", "arm64"): ("wasmtime-v52.0.1-aarch64-macos", "3b4db97627b6f58737f9fda994a861a49a38044382eaf357625233361fa57ef3"),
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


def wasmtime(work):
    """Returns the path of the program."""
    name, digest = SYSTEMS[platform.system(), platform.machine()]
    return os.path.join(fetch(work, "wasmtime", f"{WASMTIME}{name}.tar.xz", digest), "wasmtime")


class Toolchain:
    """Compiles programs to components with `awsm-bindgen build`, which fetches the
    rest of what it needs. Crystal runs with the given environment."""

    def __init__(self, work, bindgen, environment):
        self.bindgen = os.path.abspath(bindgen)
        self.environment = {**environment, "AWSM_BINDGEN_TOOLS": os.path.join(work, "tools")}

    def build(self, source, target, cache, *flags):
        """Makes the component `target`. Returns an error message, if any."""
        command = [self.bindgen, "build", source, "-o", target, "--error-trace", *flags]
        result = subprocess.run(command, capture_output=True, text=True, timeout=600, env={**self.environment, "CRYSTAL_CACHE_DIR": cache})
        # The linker only warns about functions whose types do not match.
        if result.returncode != 0 or "warning: function signature mismatch" in result.stderr:
            return f"does not compile:\n{result.stdout[-3000:]}{result.stderr[-3000:]}"
        return None

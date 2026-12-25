#!/usr/bin/env python3
"""Runs specs of Crystal's standard library in WebAssembly.

Exceptions, fibers, channels, the garbage collector and everything built on them have
to do what the specs in Crystal's own repository say, in wasmtime and in awsm. The
specs of a group become one component.

Examples that cannot pass are listed in KNOWN with the reason. Any other failure fails
the run, and so does one of these that passes. What the result of those in EITHER
says depends on the optimizer. Needs crystal 1.22; everything else is
fetched.
"""
import argparse
import concurrent.futures as futures
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

import corpus
from toolchain import Toolchain, fetch, wasmtime

HERE = os.path.dirname(os.path.abspath(__file__))
CRYSTAL = ("https://github.com/crystal-lang/crystal/archive/refs/tags/1.22.3.tar.gz", "90f2613cc004d5734fe0a0364c3fcac3918e3a50e357ae33bdcb506ac44fcbb1")
GROUPS = {
    "fibers": "exception raise fiber concurrent channel concurrent/select sync/condition_variable sync/exclusive sync/mutex sync/rw_lock sync/shared atomic",
    "memory": "gc weak_ref wait_group mutex array hash deque set",
    "strings": "string string_builder string_pool string_scanner string/utf16 string/grapheme char char/reader symbol regex regex/match_data",
    "data": "json/builder json/lexer json/parser json/pull_parser csv/csv_build csv/csv_lex csv/csv_parse csv/csv enumerable indexable indexable/mutable iterator uuid tuple named_tuple option_parser path pretty_print proc record",
    "values": "time/custom_formats time/format time/location time/span time/time uri/params uri/punycode reference object slice static_array semantic_version levenshtein random/isaac random/pcg32 random/secure bit_array bool box class comparable enum",
    "logs": "log/broadcast_backend log/builder log/context log/dispatch log/env_config log/format log/io_backend log/log log/main log/metadata log/spec benchmark",
    "io": "io/argf io/buffered io/byte_format io/delimited io/hexdump io/memory io/multi_writer io/sized io/stapled env errno file/tempfile math colorize base64 float pointer pointer/appender",
}
MODES = {"debug": [], "release": ["--release"], "stress": ["-Dgc_stress"]}
ENCODINGS = "the C library of the WASI SDK does not have the encoding"
PIPES = "WASI has no pipes"
PERMISSIONS = "WASI has no permissions of files"
KNOWN = {"strings": {
    "String encode flushes the shift state (#11992)": ENCODINGS,
    "String encode doesn't raise on invalid byte sequence": ENCODINGS,
    "String encode doesn't raise if incomplete byte sequence": ENCODINGS,
    "String encode decodes with skip": ENCODINGS,
}, "fibers": {
    "Sync::Mutex Unchecked synchronizes": PIPES,
    "Sync::Mutex Checked synchronizes": PIPES,
    "Sync::Mutex Reentrant synchronizes": PIPES,
}, "logs": {
    "Log::IOBackend creates with defaults": "Crystal's logs are written at once in WebAssembly",
    "Log::IOBackend logs messages": PIPES,
    "Log::IOBackend logs context": PIPES,
    "Log::IOBackend logs any object": PIPES,
    "Log::IOBackend formats message": PIPES,
    "Log::IOBackend uses custom formatter": PIPES,
    "Log::IOBackend yields message": PIPES,
}, "io": {
    "File .tempfile creates and writes": PERMISSIONS,
    "File .tempfile accepts single suffix argument": PERMISSIONS,
    "File .tempfile accepts prefix and suffix arguments": PERMISSIONS,
    "IO::Hexdump read prints hexdump": PIPES,
    "IO::Hexdump write prints hexdump": PIPES,
    "IO::Stapled loops back": PIPES,
    "IO::Stapled .pipe creates a bidirectional pipe": PIPES,
    "IO::Stapled .pipe with block creates a bidirectional pipe": PIPES,
}}
# These may pass or fail.
EITHER = {
    # Nothing uses the array that refers to the objects after the collection, so they are
    # garbage if the compiler notices. `churn` in guests/worker.cr tests what is used.
    "WeakRef(T) Referenced object should not be released",
}
# Those that fail when the computer is busy may be tried again.
TIMED = {"concurrent schedules intermitting sleeps"}
ATTEMPTS = 3


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--work", default=os.path.join(HERE, ".work"), help="where inputs are kept")
    parser.add_argument("--jobs", type=int, default=min(4, os.cpu_count() or 1), help="compilers to run at once")
    parser.add_argument("--mode", choices=MODES, default="debug", help="whether to optimize, or to collect garbage all the time")
    parser.add_argument("--group", action="append", choices=GROUPS, help="only these specs")
    options = parser.parse_args()
    work = os.path.abspath(options.work)
    output = os.path.join(work, "stdlib")
    shutil.rmtree(output, ignore_errors=True)
    os.makedirs(output)
    environment = corpus.environment(work)
    source = fetch(work, "crystal", *CRYSTAL)
    start = time.time()

    def program(name, path):
        target = os.path.join(output, name)
        result = subprocess.run(["crystal", "build", path, "-o", target], capture_output=True, text=True, cwd=corpus.SHARD, env={**environment, "CRYSTAL_CACHE_DIR": os.path.join(work, f"cache-{name}")})
        if result.returncode != 0:
            sys.exit(f"{path}: {result.stdout}{result.stderr}")
        return target

    def run(command, component):
        """Returns what the specs print. They read files of Crystal's repository, and
        write temporary ones. Those tagged as slow need gigabytes of memory."""
        with tempfile.TemporaryDirectory(dir=output) as files:
            arguments = ["--dir", ".", "--dir", f"{files}::/tmp", "--env", "TMPDIR=/tmp", component, "--tag", "~slow"]
            try:
                result = subprocess.run([*command, *arguments], capture_output=True, cwd=source, timeout=600)
            except subprocess.TimeoutExpired as expired:
                return (expired.stdout or b"").decode(errors="replace"), "it did not end in time"
        return result.stdout.decode(errors="replace"), result.stderr.decode(errors="replace")

    def check(group):
        """Returns what is reported for a group, and whether it is as it should be."""
        path = os.path.join(output, f"{group}.cr")
        requires = [os.path.relpath(os.path.join(source, "spec", "std", "spec_helper"), output), os.path.relpath(os.path.join(HERE, "stdlib"), output)]
        requires += [os.path.relpath(os.path.join(source, "spec", "std", f"{name}_spec"), output) for name in GROUPS[group].split()]
        with open(path, "w") as file:
            file.write('require "awsm-bindgen/runtime"\n' + "".join(f'require "{name if name.startswith(".") else "./" + name}"\n' for name in requires))
        component = os.path.join(output, f"{group}.wasm")
        error = toolchain.build(path, component, os.path.join(work, f"cache-stdlib-{group}-{options.mode}"), *MODES[options.mode])
        if error:
            return f"{group}: {error}", False
        reports, good = [f"{group}: {os.path.getsize(component) // 1024} KB"], True
        known = set(KNOWN.get(group, ()))
        for engine, command in engines.items():
            for _ in range(ATTEMPTS):
                begin = time.time()
                text, errors = run(command, component)
                summary = re.search(r"^(\d+) examples, .*", text, re.M)
                failed = set(re.findall(r"^crystal spec \S+ # (.*)", text, re.M)) - EITHER
                reports.append(f"  {engine}: {summary[0] if summary else 'no result'} ({time.time() - begin:.1f} s){f', {len(known)} known' if known else ''}")
                if not summary or not failed - known or failed - known - TIMED:
                    break
            if not summary or failed != known:
                good = False
                reports.append(f"{text[-6000:]}{errors[-3000:]}\n  unexpected: {sorted(failed - known)}, now passing: {sorted(known - failed) if summary else []}")
        return "\n".join(reports), good

    with futures.ThreadPoolExecutor(options.jobs) as pool:
        bindgen = pool.submit(program, "awsm-bindgen", "src/main.cr")
        awsm = pool.submit(program, "awsm", "lib/awsm-cli/src/cli_main.cr")
        toolchain = Toolchain(work, bindgen.result(), environment)
        engines = {"wasmtime": [wasmtime(work), "run", "-W", "exceptions=y"], "awsm": [awsm.result(), "run"]}
        failures = 0
        for report, good in pool.map(check, options.group or GROUPS):
            print(report, flush=True)
            failures += not good
    print(f"{failures} failures ({time.time() - start:.0f} s)")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()

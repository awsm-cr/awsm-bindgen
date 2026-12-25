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
    "io": "io/argf io/buffered io/byte_format io/delimited io/hexdump io/memory io/multi_writer io/sized io/stapled env errno file/tempfile math colorize base64 float pointer pointer/appender io/file_descriptor process/exit_reason process/status process/utils signal",
    "sockets": "socket/address socket/addrinfo socket/socket socket/tcp_server socket/tcp_socket socket/udp_socket",
    "http": "http/chunked_content http/client/client http/cookie http/cookies http/formdata http/headers http/http http/params http/status http/server/request_processor http/server/response http/server/handlers/error_handler http/server/handlers/handler http/server/handlers/log_handler http/server/handlers/websocket_handler",
}
# What the programs have to do before the specs. Some break connections with an option
# that WASI does not have.
PREPARATIONS = {"http": """require "http"
class Socket
  def linger=(value : Int?)
    value
  end
end
"""}
MODES = {"debug": [], "release": ["--release"], "stress": ["-Dgc_stress"]}
ENCODINGS = "the C library of the WASI SDK does not have the encoding"
DESCRIPTORS = "WASI cannot copy descriptors, or pass them on to other programs"
UNIX = "WASI has no UNIX sockets"
INTERFACES = "WASI does not know interfaces of the network"
OPTIONS = "WASI has no such option for sockets"
PERMISSIONS = "WASI has no permissions of files"
KNOWN = {"strings": {
    "String encode flushes the shift state (#11992)": "the C library of the WASI SDK, like that of Alpine Linux, does not write this encoding",
}, "logs": {
    "Log::IOBackend creates with defaults": "Crystal's logs are written at once in WebAssembly",
}, "io": {
    "File .tempfile creates and writes": PERMISSIONS,
    "File .tempfile accepts single suffix argument": PERMISSIONS,
    "File .tempfile accepts prefix and suffix arguments": PERMISSIONS,
    "IO::FileDescriptor #tty? returns false for null device": "WASI has no devices",
    "IO::FileDescriptor reopens": DESCRIPTORS,
    "IO::FileDescriptor close_on_exec can be disabled and reenabled": DESCRIPTORS,
    "IO::FileDescriptor close_on_exec is copied on reopen": DESCRIPTORS,
}, "sockets": {
    "Socket::Address .parse parses UNIX": UNIX,
    "Socket::UNIXAddress transforms into a C struct and back": UNIX,
    "Socket::UNIXAddress to_s": UNIX,
    "Socket::UNIXAddress #==": UNIX,
    "Socket::UNIXAddress accepts `Path` input": UNIX,
    "Socket::UNIXAddress .parse parses relative": UNIX,
    "Socket::UNIXAddress .parse parses relative subpath": UNIX,
    "Socket::UNIXAddress .parse parses relative dot": UNIX,
    "Socket::UNIXAddress .parse relative with": UNIX,
    "Socket::UNIXAddress .parse parses absolute": UNIX,
    "Socket::UNIXAddress .parse ignores params": UNIX,
    "Socket ==": UNIX,
    "Socket .unix creates a unix socket": UNIX,
    "Socket sends datagram over unix socket": UNIX,
    "Socket .set_blocking and .get_blocking": "fibers wait for sockets, whatever this says",
    "Socket::IPAddress #zone_id looks up loopback interface index by name": INTERFACES,
    "Socket::IPAddress #zone_id looks up loopback interface name by index": INTERFACES,
    "UDPSocket supports IPv6 dual stack": OPTIONS,
    "UDPSocket using IPv4 joins and transmits to multicast groups": OPTIONS,
    "UDPSocket sends broadcast message": OPTIONS,
}, "http": {
    "HTTP::Client retry does not affect implicit compression (#11354)": "this needs zlib",
}}
# These may pass or fail.
EITHER = {
    # Nothing uses the array that refers to the objects after the collection, so they are
    # garbage if the compiler notices. `churn` in guests/worker.cr tests what is used.
    "WeakRef(T) Referenced object should not be released",
    # There are only some with IPv6.
    "UDPSocket using IPv6 joins and transmits to multicast groups",
    # The clock of WASI may not have advanced, so that this takes no time.
    "HTTP::LogHandler logs",
    "HTTP::LogHandler logs to custom logger",
    "HTTP::LogHandler log failed request",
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

    def run(command, network, component):
        """Returns what the specs print. They read files of Crystal's repository, and
        write temporary ones. Those tagged as slow need gigabytes of memory."""
        with tempfile.TemporaryDirectory(dir=output) as files:
            arguments = [*network, "--dir", ".", "--dir", f"{files}::/tmp", "--env", "TMPDIR=/tmp", component, "--tag", "~slow"]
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
            file.write('require "awsm-bindgen/runtime"\n' + PREPARATIONS.get(group, "") + "".join(f'require "{name if name.startswith(".") else "./" + name}"\n' for name in requires))
        component = os.path.join(output, f"{group}.wasm")
        error = toolchain.build(path, component, os.path.join(work, f"cache-stdlib-{group}-{options.mode}"), *MODES[options.mode])
        if error:
            return f"{group}: {error}", False
        reports, good = [f"{group}: {os.path.getsize(component) // 1024} KB"], True
        known = set(KNOWN.get(group, ()))
        for engine, (command, network) in engines.items():
            for _ in range(ATTEMPTS):
                begin = time.time()
                text, errors = run(command, network if group in ("sockets", "http") else [], component)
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
        # Specs that need `openssl` for some examples only.
        stubs = os.path.join(output, "stubs")
        os.makedirs(stubs)
        with open(os.path.join(stubs, "openssl.cr"), "w"):
            pass
        toolchain = Toolchain(work, bindgen.result(), {**environment, "CRYSTAL_PATH": stubs + os.pathsep + environment["CRYSTAL_PATH"]})
        engines = {"wasmtime": ([wasmtime(work), "run", "-W", "exceptions=y"], ["-S", "inherit-network,allow-ip-name-lookup"]), "awsm": ([awsm.result(), "run"], ["--allow-network"])}
        failures = 0
        for report, good in pool.map(check, options.group or GROUPS):
            print(report, flush=True)
            failures += not good
    print(f"{failures} failures ({time.time() - start:.0f} s)")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()

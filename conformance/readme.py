#!/usr/bin/env python3
"""Follows the README: compiles the component and the host of its example with the
commands there, and runs them.

A block of code after a line that ends with the name of a file and a colon goes
into that file. What the README downloads is checked against toolchain.py. Needs
crystal; everything else is fetched.
"""
import argparse
import os
import re
import shutil
import subprocess
import sys

import corpus
import toolchain

HERE = os.path.dirname(os.path.abspath(__file__))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("awsm", help="the program of awsm-cli")
    parser.add_argument("--work", default=os.path.join(HERE, ".work"), help="where inputs are kept")
    options = parser.parse_args()
    work = os.path.abspath(options.work)
    project = os.path.join(work, "readme")
    shutil.rmtree(project, ignore_errors=True)
    os.makedirs(os.path.join(project, "bin"))
    with open(os.path.join(corpus.SHARD, "README.md")) as file:
        text = file.read()

    files = {name: code for name, code in re.findall(r"`(\S+)`:\n\n```\w+\n(.*?)```", text, re.S)}
    if set(files) != {"wit/app.wit", "src/host.cr", "src/lines.cr"}:
        sys.exit(f"the README has the files {sorted(files)}")
    for name, code in files.items():
        os.makedirs(os.path.dirname(os.path.join(project, name)), exist_ok=True)
        with open(os.path.join(project, name), "w") as file:
            file.write(code)
    shutil.copy(os.path.join(corpus.SHARD, "README.md"), project)

    section = text[text.index("## Components in Crystal"):text.index("### What is generated for components")]
    downloads, build = re.findall(r"```bash\n(.*?)```", section, re.S)
    urls = re.findall(r"https://\S+", downloads)
    if urls != [toolchain.SDK + "$sdk.tar.gz", toolchain.ADAPTER[0]]:
        sys.exit(f"the README downloads {urls}")
    for path in (toolchain.sdk(work), toolchain.adapter(work)):
        os.symlink(path, os.path.join(project, os.path.basename(path)))

    environment = corpus.environment(work)
    environment["PATH"] = os.path.join(project, "bin") + os.pathsep + environment["PATH"]
    environment["sdk"] = toolchain.system()[0][0]
    environment["CRYSTAL_CACHE_DIR"] = os.path.join(work, "cache-readme")
    os.symlink(os.path.abspath(options.awsm), os.path.join(project, "bin", "awsm"))

    def run(command, **more):
        return subprocess.run(command, cwd=project, env=environment, check=True, timeout=600, **more)

    run(["crystal", "build", os.path.join(corpus.SHARD, "src", "cli.cr"), "-o", "bin/awsm-bindgen"])
    run(["sh", "-ex"], input=build, text=True)
    run(["awsm-bindgen", "wit", "-o", "src/app.cr"])
    run(["crystal", "build", "src/host.cr", "-o", "bin/host"])
    output = run(["bin/host"], stdout=subprocess.PIPE, text=True).stdout
    expected = f"Awsm::Bindings::Ok(UInt32)(@value={text.count(chr(10))})\n"
    print(output, end="")
    if output != expected:
        sys.exit(f"expected {expected}")


if __name__ == "__main__":
    main()

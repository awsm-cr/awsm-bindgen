#!/usr/bin/env python3
"""Generates bindings for random WIT packages with hostile names, and compiles them.

Names are keywords of Crystal, methods that every object has, constants of the
standard library, what generated code itself uses, and names that are nearly the
same. Documentation contains what could end a comment or start a macro. For each
world, bindings for hosts are compiled, linked with a component and instantiated,
as run.py does, and with --guest those for guests are checked by the compiler. Code
that does not compile fails the run, as does code that the formatter would change
and a package that wasm-tools takes and awsm-bindgen does not.

Packages depend only on --seed. Needs crystal, and `wasm-tools` on PATH (or
WASM_TOOLS).
"""
import argparse, concurrent.futures as futures, os, random, shutil, subprocess, sys, time

import corpus, run

KEYWORDS = """abstract alias annotation as asm begin break case class def do else elsif end ensure enum extend false for fun
if in include instance-sizeof is-a lib macro module next nil nil-q of offsetof out pointerof private protected require rescue
responds-to return select self sizeof struct super then true type typeof uninitialized union unless until verbatim when while with
yield""".split()
METHODS = """allocate argv at-exit call caller clone crystal-type-id drop dup each equals finalize fetch gets hash implement
initialize inspect instance itself lift link loop lower main name new not object-id p pp print puts raise same send size sleep
spawn tap to-json to-s to-u32 to-unsafe try unsafe-as value values method-missing inherited included""".split()
CONSTANTS = """array awsm bindings bool builtins bytes channel char component context crystal deque enumerable error exception
exports fiber file flags float32 function future gc guest handle hash-map host i-o implementation imports indexable int32
interface iterator kernel list lib-c none nothing object option own pointer proc process programme random reference regex resource
result set slice static-array stream string struct-type symbol system time tuple type-node uint8 union-type value-type wasi""".split()
LOCALS = """a address arg arg0 args argument block buffer bytes-size component-instance count data element func i index input io
item items length linker lowered memory offset output param params pointer-of ptr rep results ret self-value state store
target temp tmp type-name value0 variant world x""".split()
NEARLY = """foo-bar foobar fo-obar FOO-bar foo-BAR f-oo-bar foo-b-ar foo1-bar foo1bar a-b ab A-b-c abc x-y-z xyz X-y""".split()
DOCUMENTATION = ["ends */ here", "#{raise %(interpolated)}", "{% raise %(macro) %}", "{{ system(%(true)) }}", "\\", "\\n end; end; raise 1",
                 "`backticks` and ``` fences", '"""', "'", "# :nodoc:", ":nodoc:", ":ditto:", ":inherit:", "ends with a backslash \\",
                 "é \u4e2d \U0001f600", "tab\there", "%(", "<<-HERE", "__END__", "@[Link(ldflags: %(x))]", "    indented", ""]
PRIMITIVES = ["bool", "u8", "s8", "u16", "s16", "u32", "s32", "u64", "s64", "f32", "f64", "char", "string", "error-context"]


class Names:
    """Picks names that WIT allows together, which ignores case and hyphens."""

    def __init__(self, pick):
        self.pick, self.used = pick, set()

    def new(self):
        while True:
            name = self.pick.choice(self.pick.choice([KEYWORDS, METHODS, CONSTANTS, LOCALS, NEARLY]))
            if self.pick.random() < 0.15:
                name += "-" + self.pick.choice(self.pick.choice([KEYWORDS, METHODS, CONSTANTS, LOCALS]))
            if self.pick.random() < 0.05:
                name = name.upper()
            if self.take(name):
                return "%" + name


    def take(self, name):
        """Whether *name* was free. It is not any more."""
        key = name.lower().replace("-", "").replace("%", "")
        free = key not in self.used
        self.used.add(key)
        return free


class Package:
    def __init__(self, number):
        self.pick = random.Random(number)
        self.interfaces = {}
        names = Names(self.pick)
        # Names of packages are lower case.
        package = Names(self.pick)
        lines = [f"package {package.new().lower()}:{package.new().lower()}{self.pick.choice(['', '@1.2.3', '@0.1.0-rc.1'])};"]
        for _ in range(self.pick.randint(1, 3)):
            name = names.new()
            text, types = self.interface(name)
            lines.append(text)
            self.interfaces[name] = types
        for _ in range(self.pick.randint(1, 2)):
            lines.append(self.world(names.new()))
        self.text = "\n".join(lines)

    def documentation(self):
        if self.pick.random() < 0.7:
            return ""
        if self.pick.random() < 0.3:
            return f"/** {self.pick.choice([text for text in DOCUMENTATION if '*/' not in text])} */\n"
        return "".join(f"/// {self.pick.choice(DOCUMENTATION)}\n" for _ in range(self.pick.randint(1, 3)))

    def but_char(self, make):
        """A type that streams can have. wasm-tools does not take `char`."""
        return next(type for type in iter(make, None) if type != "char")

    def type(self, types, depth=0):
        """A type, made of *types*, which are pairs of a name and what it is."""
        kind = self.pick.randrange(14 if depth < 3 else 6)
        if kind < 3 or kind < 6 and not types:
            return self.pick.choice(PRIMITIVES)
        if kind < 6:
            name, what = self.pick.choice(types)
            return f"borrow<{name}>" if what == "borrow" else name
        inner = lambda: self.type([entry for entry in types if entry[1] != "borrow"], depth + 1)
        return [lambda: f"list<{inner()}>", lambda: f"option<{inner()}>", lambda: f"tuple<{inner()}, {inner()}>", lambda: f"tuple<{inner()}>",
                lambda: f"result<{inner()}, {inner()}>", lambda: f"result<_, {inner()}>",
                lambda: f"stream<{self.but_char(inner)}>", lambda: f"future<{inner()}>"][kind - 6]()

    def function(self, types, *taken):
        """What comes after the name of a function. Its parameters do not have the names *taken*."""
        names = Names(self.pick)
        for name in taken:
            names.take(name)
        types = types + [(name, "borrow") for name, what in types if what == "resource"]
        parameters = ", ".join(f"{names.new()}: {self.type(types)}" for _ in range(self.pick.randint(0, 4)))
        result = f" -> {self.type([entry for entry in types if entry[1] != 'borrow'])}" if self.pick.random() < 0.7 else ""
        return f"func({parameters}){result};"

    def definitions(self, names, types):
        """Definitions of types and functions. Adds the types to *types*."""
        lines = []
        for _ in range(self.pick.randint(0, 6)):
            name, inside, kind = names.new(), Names(self.pick), self.pick.randrange(7)
            each = lambda low, high, make: ", ".join(self.documentation() + make() for _ in range(self.pick.randint(low, high)))
            lines.append(self.documentation())
            if kind == 0:
                lines.append(f"record {name} {{ {each(1, 5, lambda: f'{inside.new()}: {self.type(types)}')} }}")
            elif kind == 1:
                lines.append(f"variant {name} {{ {each(1, 5, lambda: inside.new() + (f'({self.type(types)})' if self.pick.random() < 0.6 else ''))} }}")
            elif kind == 2:
                lines.append(f"enum {name} {{ {each(1, 9, inside.new)} }}")
            elif kind == 3:
                lines.append(f"flags {name} {{ {each(1, 32, inside.new)} }}")
            elif kind == 4:
                lines.append(f"type {name} = {self.but_char(lambda: self.type(types))};")
            else:
                known = types + [(name, "resource")]
                inside.take(name)
                lines.append(f"resource {name} {{")
                if self.pick.random() < 0.5:
                    lines.append(f"constructor({', '.join(f'{parameters.new()}: {self.type(types)}' for parameters in [Names(self.pick)] for _ in range(self.pick.randint(0, 3)))});")
                for _ in range(self.pick.randint(0, 5)):
                    lines += [self.documentation(), f"{inside.new()}: {self.pick.choice(['', '', 'static '])}{self.pick.choice(['', '', 'async '])}{self.function(known, 'self')}"]
                lines.append("}")
            types.append((name, "resource" if kind > 4 else "value"))
        for _ in range(self.pick.randint(0, 4)):
            lines += [self.documentation(), f"{names.new()}: {self.pick.choice(['', '', 'async '])}{self.function(types)}"]
        return lines

    def uses(self, names, types):
        lines = []
        for interface, theirs in self.interfaces.items():
            some = [entry for entry in theirs if self.pick.random() < 0.3]
            if some:
                renamed = [(entry, names.new()) for entry in some]
                lines.append(f"use {interface}.{{{', '.join(f'{entry[0]} as {name}' for entry, name in renamed)}}};")
                types += [(name, entry[1]) for entry, name in renamed]
        return lines

    def interface(self, name):
        names, types = Names(self.pick), []
        lines = self.uses(names, types) + self.definitions(names, types)
        return f"{self.documentation()}interface {name} {{\n" + "\n".join(filter(None, lines)) + "\n}\n", types

    def world(self, name):
        # Everything in a world shares one scope, apart from what is exported.
        names, exported, types = Names(self.pick), Names(self.pick), []
        lines = self.uses(names, types)
        for interface in self.interfaces:
            lines += [f"{word} {interface};" for word in ("import", "export") if self.pick.random() < 0.5]
        for word, scope in (("import", names), ("export", exported)):
            for _ in range(self.pick.randint(0, 3)):
                own = scope.new()
                exported.take(own)
                names.take(own)
                if self.pick.random() < 0.3:
                    inner = []
                    lines.append(f"{word} {own}: interface {{\n" + "\n".join(filter(None, self.definitions(Names(self.pick), inner))) + "\n}")
                else:
                    lines += [self.documentation(), f"{word} {own}: {self.pick.choice(['', '', 'async '])}{self.function(types)}"]
        return f"{self.documentation()}world {name} {{\n" + "\n".join(filter(None, lines)) + "\n}\n"


def guests(output, environment, index, worlds):
    """Checks the bindings of some worlds for guests, without making code. Returns what went wrong."""
    problems = []
    for name, world, module in worlds:
        source = os.path.join(output, f"use_{module}.cr")
        with open(source, "w") as file:
            file.write(f'require "./{module}"\nrequire "{os.path.relpath(corpus.HERE, output)}/guest_driver"\ndrive({module})\n')
        command = ["crystal", "build", "--no-codegen", "--target", "wasm32-unknown-wasi", "-Dwithout_mt", "-Dawsm_bindgen", "--error-trace", source]
        build = subprocess.run(command, capture_output=True, text=True, env={**environment, "CRYSTAL_CACHE_DIR": os.path.join(output, "..", f"cache{index}")})
        if build.returncode != 0:
            problems.append(f"{name} {world} ({module}) does not compile for guests:\n{(build.stdout + build.stderr)[-3000:]}")
    return problems


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("generate", help="generate.cr, compiled")
    parser.add_argument("--work", default=os.path.join(corpus.HERE, ".work", "fuzz"), help="where files are kept")
    parser.add_argument("--seed", type=int, default=1, help="number of the first package")
    parser.add_argument("--count", type=int, default=50, help="packages to generate")
    parser.add_argument("--guest", action="store_true", help="check bindings for guests instead of hosts")
    parser.add_argument("--jobs", type=int, default=min(6, os.cpu_count() or 1), help="compilers to run at once")
    options = parser.parse_args()
    tools, start = os.environ.get("WASM_TOOLS", "wasm-tools"), time.time()
    work = os.path.abspath(options.work)
    output, sources = os.path.join(work, "bindings"), os.path.join(work, "packages")
    for directory in (output, sources):
        shutil.rmtree(directory, ignore_errors=True)
        os.makedirs(directory)

    cases, refused = {}, 0
    for number in range(options.seed, options.seed + options.count):
        path = os.path.join(sources, f"{number}.wit")
        with open(path, "w") as file:
            file.write(Package(number).text)
        parsed = subprocess.run([tools, "component", "wit", "--all-features", path], capture_output=True, text=True)
        if parsed.returncode == 0:
            cases[str(number)] = path
        elif "depends on an interface in incompatible ways" in parsed.stderr:
            refused += 1
        else:
            sys.exit(f"{path} is not valid: {parsed.stderr}")
    worlds, failures = corpus.generate(options.generate, cases, output, *(["guest"] if options.guest else []))
    print(f"{len(cases)} packages with {len(worlds)} worlds, {refused} contradict themselves ({time.time() - start:.0f} s)", flush=True)

    environment = corpus.environment(work)
    split = lambda: [(index, items) for index in range(options.jobs) if (items := worlds[index::options.jobs])]
    with futures.ThreadPoolExecutor(options.jobs) as pool:
        if options.guest:
            for problems in pool.map(lambda item: guests(output, environment, *item), split()):
                failures += problems
        else:
            made = list(pool.map(lambda item: run.component(tools, cases[item[0]], item[1], os.path.join(output, item[2] + ".wasm")), worlds))
            # It gives types that worlds use names of its own, which are not always allowed together.
            conflicts = [bool(error and "conflicts with previous name `import-type-" in error) for error in made]
            failures += [f"{name} {world}: wasm-tools cannot make a component: {error}"
                         for (name, world, _), error, conflict in zip(worlds, made, conflicts) if error and not conflict]
            worlds = [world for world, error in zip(worlds, made) if not error]
            print(f"{sum(conflicts)} worlds left out, for which wasm-tools has no component", flush=True)
            failures += filter(None, pool.map(lambda item: run.batch(output, environment, *item), split()))
    formatted = subprocess.run(["crystal", "tool", "format", "--check", output], capture_output=True, text=True)
    if formatted.returncode != 0:
        failures.append(f"`crystal tool format` changes generated code:\n{formatted.stderr[-2000:]}")
    for failure in failures:
        print(failure)
    print(f"{len(worlds)} worlds from seed {options.seed}, {len(failures)} failures ({time.time() - start:.0f} s)")
    sys.exit(1 if failures or not worlds else 0)


if __name__ == "__main__":
    main()

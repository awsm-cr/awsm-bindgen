# Conformance

`run.py` generates bindings for every world in 232 WIT packages, and puts all of the generated code to use:

- the packages that [wit-bindgen](https://github.com/bytecodealliance/wit-bindgen) 0.64.1 tests its code generators with (`tests/codegen`, including its submodules),
- those of its run-time tests (`tests/runtime`), and
- the interfaces of WASI 0.2.12 and 0.3.3.

For each world, `wasm-tools` makes a component with the same imports and exports. The bindings implement and link all imports, and instantiate the component, which compares all types. Every generated method is compiled; since the components have no code, none is called. Generated code must also be formatted.

```bash
crystal build conformance/generate.cr -o generate
python3 conformance/run.py ./generate
```

This needs `wasm-tools` 1.264.0, on `PATH` or as `WASM_TOOLS`. Inputs are fetched by pinned commits and kept in `conformance/.work`. `--only codegen/map` selects packages by their names.

`fuzz.py` does the same with random packages, whose names and documentation are chosen to break generated code: keywords and methods of Crystal, constants of its standard library, what the generated code uses itself, and names that are nearly the same. With `--guest`, the compiler checks the bindings for guests instead, without making components. Packages depend only on `--seed`.

```bash
python3 conformance/fuzz.py ./generate --seed 1 --count 100
python3 conformance/fuzz.py ./generate --seed 1 --count 100 --guest
```

What happens in calls to hosts is covered by the specs. They pass every kind of type through generated imports and exports of the components in `spec/guests`. These are written in Rust; `spec/guests/build.sh` builds them. `union`s and returned `error-context`s are missing from the Rust toolchain or do not work there, so `spec/awsm/bindings/echo.wat` covers those.

## Components in Crystal

These need `wasm-tools`. `awsm-bindgen build` fetches what it needs to compile, and `toolchain.py` wasmtime. Both check hashes.

```bash
crystal build src/main.cr -o awsm-bindgen
python3 conformance/guest_worlds.py ./generate ./awsm-bindgen
python3 conformance/guests.py
python3 conformance/readme.py
python3 conformance/stdlib.py
```

- `guest_worlds.py` generates bindings for guests from the same 232 packages with 368 worlds. Each world becomes a program that implements all exports and uses everything else, and is built into a component. `wasm-tools` has to find that valid, and its imports and exports have to be those of the world. `--part 1/4` does a quarter of the worlds.
- `guests.py` builds the programs in `guests`. `caller` and `implementer` do the same as the Rust programs of these names in `spec/guests`, and have to pass the same specs. `driver` passes edge values of every type, resources, streams, futures and errors through both, and compares what comes back: in wasmtime 52.0.1 with every combination of Crystal and Rust, and in awsm. `boss` calls functions of `worker` that need fibers, exceptions and garbage collection, several at once. It also calls `late`, which reads arguments long after they were passed, and `impatient`, which cancels calls; no compiler generates these, so they are written in WAT. `memory` checks that objects stay when the optimizer keeps nothing but an address right after or before them, and that garbage is collected in time if there is little memory. `garbage` drops many large buffers and other objects, and checks that nothing keeps them, such as numbers in constant data or what other functions left on the stack. All of this is done with and without optimizations; `--mode` chooses one.
- `interruption.cr` needs no tools. It checks that what `awsm-bindgen build` does for fibers and garbage collection changes nothing else: random programs with nested loops, tables of branches, exceptions, variables of all types and operands that wait during calls run as they are, and then with every interruption that is possible. Both have to log and return the same. `crystal build conformance/interruption.cr -o interruption`, then `./interruption --seed 1 --count 1000`.
- `stdlib.py` runs specs of Crystal 1.22.3's own standard library, which are fetched by hash, in wasmtime and in awsm: 7,240 examples about exceptions, fibers, channels, `select`, locks, the garbage collector, weak references, strings, `Regex`, collections, JSON, CSV, time, logs and IO. 22 of them are known to fail in WebAssembly, for reasons that the script lists; the run fails if any other does, or if one of these does not. `--mode release` optimizes, `--mode stress` collects garbage after every few kilobytes (`-Dgc_stress`; `-Dgc_stress=1` does so in every round of loops that allocate, but some specs need more time than that leaves them), and `--group fibers` chooses some. Specs that need C libraries that nobody has for WebAssembly are left out: OpenSSL, zlib, GMP, libyaml and libxml2.
- `readme.py` follows the README: it compiles the component and the host there with the commands there, and runs them.

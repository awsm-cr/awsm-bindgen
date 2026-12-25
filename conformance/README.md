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

What happens in calls to hosts is covered by the specs. They pass every kind of type through generated imports and exports of the components in `spec/guests`. These are written in Rust; `spec/guests/build.sh` builds them. `union`s and returned `error-context`s are missing from the Rust toolchain or do not work there, so `spec/awsm/bindings/echo.wat` covers those.

## Components in Crystal

These need `wasm-ld`, `wasm-tools`, and the `awsm` command. The rest of the toolchain is fetched by `toolchain.py`, which checks hashes.

```bash
crystal build lib/awsm-cli/src/cli_main.cr -o awsm
python3 conformance/guest_worlds.py ./generate ./awsm
python3 conformance/guests.py ./awsm
python3 conformance/readme.py ./awsm
```

- `guest_worlds.py` generates bindings for guests from the same 232 packages with 368 worlds. Each world becomes a program that implements all exports and uses everything else, and is built into a component. `wasm-tools` has to find that valid, and its imports and exports have to be those of the world. `--part 1/4` does a quarter of the worlds.
- `guests.py` builds the programs in `guests`. `caller` and `implementer` do the same as the Rust programs of these names in `spec/guests`, and have to pass the same specs. `driver` passes edge values of every type, resources, streams, futures and errors through both, and compares what comes back: in wasmtime 52.0.1 with every combination of Crystal and Rust, and in awsm. All of this is done with and without optimizations.
- `readme.py` follows the README: it compiles the component and the host there with the commands there, and runs them.

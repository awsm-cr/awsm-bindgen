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

What happens in calls is covered by the specs. They pass every kind of type through generated imports and exports of the components in `spec/guests`. These are written in Rust; `spec/guests/build.sh` builds them. `union`s and returned `error-context`s are missing from the Rust toolchain or do not work there, so `spec/awsm/bindings/echo.wat` covers those.

#!/bin/sh
# Builds the guests for the specs, which are kept in the repository. Needs Rust
# with the target wasm32-unknown-unknown, and wasm-tools.
set -e
cd "$(dirname "$0")"
# Paths of this machine must not get into the components.
export RUSTFLAGS="--remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=cargo --remap-path-prefix=$(rustc --print sysroot)=rust --remap-path-prefix=$PWD=guests"
for world in caller implementer; do
  cargo build --quiet --locked --release --target wasm32-unknown-unknown --features "$world"
  "${WASM_TOOLS:-wasm-tools}" component new target/wasm32-unknown-unknown/release/guests.wasm -o "${1:-.}/$world.wasm"
done

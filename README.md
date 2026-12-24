# awsm-bindgen

> [!WARNING]
> **Experimental.** Generated bindings are **not** yet connected to the component runtime.

[![CI](https://github.com/awsm-cr/awsm-bindgen/actions/workflows/ci.yml/badge.svg)](https://github.com/awsm-cr/awsm-bindgen/actions/workflows/ci.yml)

Pure-Crystal **WebAssembly Interface Types (WIT) to Crystal** strongly-typed bindings generator built on [`awsm-wit`](https://github.com/awsm-cr/awsm-wit).

`awsm-bindgen` parses WIT packages, interfaces, and worlds and emits idiomatic, syntax-valid Crystal code with full `ComponentValue` codecs, host-side abstract traits & dispatch registries, and guest-side typed wrapper classes.

## Features

- **Complete WIT Type Mapping**:
  - Primitives: `bool`, `u8`–`u64`, `s8`–`s64`, `f32`/`f64`, `char`, `string`
  - Compound types:
    - `record` → Crystal `struct` with `getter`s, `initialize`, and `to_component_value` / `from_component_value`
    - `enum` → Crystal `enum` with `SCREAMING_SNAKE_CASE` members and codecs
    - `flags` → Crystal `@[Flags] enum` with `SCREAMING_SNAKE_CASE` members and codecs
    - `variant` → Crystal tagged union (`abstract struct` + per-case structs + factory methods)
    - `option<T>` → `T?`
    - `result<T, E>` → `Awsm::Bindgen::Result(T, E)`
    - `list<u8>` → `Bytes`, `list<T>` → `Array(T)`
    - `tuple<A, B, ...>` → `{A, B, ...}`
    - `resource` → Crystal class wrapping a `UInt32` handle with constructor, methods, statics, and `drop`
    - WASI 0.3 async types: `stream<T>` → `StreamHandle(T)`, `future<T>` → `FutureHandle(T)`, `error-context` → `ErrorContextHandle`
    - `type` aliases → Crystal `alias` (resolved transitively in codecs)
- **Keyword-Safe Naming (`Awsm::Bindgen::Naming`)**:
  - Converts WIT kebab-case (`my-type`, `get-user`, `http-status`) to `PascalCase`, `snake_case`, and `SCREAMING_SNAKE_CASE`
  - Automatically escapes Crystal reserved keywords (`type` → `type_`, `end` → `end_`, `begin` → `begin_`, `module` → `module_`)
- **Host & Guest Bindings**:
  - Host `module Host` with `abstract def`s, `dispatch_host_call`, and `register_host_functions(registry)`
  - Guest `class Guest` wrapping `Awsm::Bindgen::Invoker` with strongly-typed method signatures
- **Single-File & Multi-File Output + CLI**:
  - `Awsm::Bindgen.generate` for single-file output
  - `Awsm::Bindgen.generate_files` for per-interface/world files
  - `awsm-bindgen` CLI supporting `--world`, `--module`, `--output`, `--multi-file`, `--host-only`, `--guest-only`, and `--no-docs`

## Installation

Add `awsm-bindgen` to your `shard.yml`:

```yaml
dependencies:
  awsm-bindgen:
    github: awsm-cr/awsm-bindgen
```

Run `shards install`.

## Example: WIT → Crystal

Given a WIT file:

```wit
package example:greeter@0.1.0;

interface greet {
  record person {
    name: string,
    age: u32,
  }

  enum tone {
    formal,
    casual,
  }

  hello: func(target: person, tone: tone) -> string;
}
```

Generate Crystal bindings programmatically:

```crystal
require "awsm-bindgen"

code = Awsm::Bindgen.generate(
  wit_source,
  Awsm::Bindgen::Options.new(
    module_name: "GreeterBindings",
    generate_host: true,
    generate_guest: true,
    include_docs: true,
  )
)

puts code
```

This emits strongly-typed Crystal code:

```crystal
module GreeterBindings
  module Greet
    struct Person
      getter name : String
      getter age : UInt32
      # initialize, to_component_value, self.from_component_value ...
    end

    enum Tone : UInt32
      FORMAL = 0
      CASUAL = 1
      # to_component_value, self.from_component_value ...
    end

    module Host
      abstract def hello(target : Person, tone : Tone) : String
      # dispatch_host_call, register_host_functions ...
    end

    class Guest
      def hello(target : Person, tone : Tone) : String
        # encodes args, invokes component, decodes result ...
      end
    end
  end
end
```

## CLI Usage

Build and run the CLI target:

```bash
shards build
./bin/awsm-bindgen --module MyApp::Wasi --world app --output src/bindings.cr wit/app.wit
```

Available flags:

- `-w, --world=NAME` — Target WIT world name
- `-m, --module=NAME` — Root Crystal module namespace
- `-o, --output=PATH` — Output file path (or directory when combined with `--multi-file`)
- `--multi-file` — Emit one `.cr` file per interface/world
- `--host-only` — Generate host-side bindings only
- `--guest-only` — Generate guest-side bindings only
- `--no-docs` — Omit generated Crystal doc comments
- `-v, --version` — Print version
- `-h, --help` — Print help

## Development & Testing

```bash
crystal spec
crystal spec -Dmt
crystal tool format --check
crystal docs
```

## License

MIT — see [LICENSE](LICENSE).

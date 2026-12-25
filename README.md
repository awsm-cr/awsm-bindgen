# awsm-bindgen

[![CI](https://github.com/awsm-cr/awsm-bindgen/actions/workflows/ci.yml/badge.svg)](https://github.com/awsm-cr/awsm-bindgen/actions/workflows/ci.yml)

Generates typed Crystal code from a [WIT](https://github.com/awsm-cr/awsm-wit) world, for either side of it:

- Programs that run WebAssembly components with [`awsm-component-runtime`](https://github.com/awsm-cr/awsm-component-runtime) get modules to implement what a component imports, and classes to call what it exports.
- [Components written in Crystal](#components-in-crystal) get functions to call what they import, and modules to implement what they export. This works with limits, which come from Crystal's support for WebAssembly.

```yaml
dependencies:
  awsm-bindgen:
    github: awsm-cr/awsm-bindgen
```

## Example

`wit/app.wit`:

```wit
package example:app;

interface files {
  resource file {
    read: func() -> list<u8>;
  }
  variant problem { missing, denied(string) }
  open: func(path: string) -> result<file, problem>;
}

world app {
  import files;
  export count-lines: func(path: string) -> result<u32, string>;
}
```

Generate the bindings with `shards build awsm-bindgen && bin/awsm-bindgen wit -o src/app.cr`, or whenever the program is compiled:

```crystal
{{ run("awsm-bindgen/cli", "wit") }}
```

Then implement the imports and call the exports, for example in `src/host.cr`:

```crystal
require "awsm-wasi"
require "./app"

alias Files = App::Example::App::Files

class HostFile
  include Files::File

  def initialize(@path : String)
  end

  def read(caller : Awsm::Component::Caller) : Bytes
    File.read(@path).to_slice
  end
end

class Host
  include Awsm::Bindings
  include Files::Host

  def open(caller : Awsm::Component::Caller, path : String) : Ok(Files::File) | Err(Files::Problem)
    return Err.new(Files::Problem.missing) unless File.exists?(path)
    Ok(Files::File).new(HostFile.new(path))
  end
end

linker = Awsm::Component::Linker.new
App.link(linker)
Files.link(linker, Host.new)

# Most components use WASI, whatever their world says.
store = Awsm::Component::Store.new
Awsm::WASI::Preview2.link(linker)
store.attach(Awsm::WASI::Host.new(Awsm::WASI::Config.new))

component = Awsm::Component.load(File.read("app.wasm").to_slice)
app = App.instantiate(store, linker, component)
p app.count_lines("README.md") # => Awsm::Bindings::Ok(UInt32)(@value=137)
```

## What is generated

One module, named after the world or by `--module`:

| | |
| --- | --- |
| `App::Example::App::Files` | an imported interface: its types, `Host` with the functions to implement, a module for each resource, and `link` |
| `App::Host`, `App.link` | the same for functions that the world imports directly. `App.link` also defines interfaces that only have types, so always call it |
| `App::Exports::…` | exported interfaces, with a class for each resource |
| `App.instantiate` | checks that a component fits the world, and returns an `App::Instance` with a method for each exported function and interface |

`link` takes the host, or a block that chooses one for each call. The bindings use an ordinary `Linker`, so interfaces can also come from elsewhere, such as WASI from [`awsm-wasi`](https://github.com/awsm-cr/awsm-wasi).

If the world itself mentions such interfaces, name them, their package or namespace when generating the bindings, as in `--external=wasi`. Nothing has to be implemented for them then, and their resources are `Awsm::Component::Resource`s, which can be passed between what implements them and the component. Define them in the linker first:

```crystal
Awsm::WASI::Preview2.link(linker)
App.link(linker)
app.write_report(Awsm::WASI::Preview2.output_stream(host, STDOUT)) # export write-report: func(to: output-stream);
```

| WIT | Crystal |
| --- | --- |
| `u8`, `f64`, `char`, `string`, … | `UInt8`, `Float64`, `Char`, `String`, … |
| `list<u8>`, `list<T>` | `Bytes`, `Array(T)`; also for a fixed length |
| `map<K, V>`, `tuple<A, B>` | `Hash(K, V)`, `Tuple(A, B)` |
| `option<T>` | `T?`; `Some(T)?` if `T` can be nil itself |
| `result<T, E>` | `Ok(T) \| Err(E)` |
| `record` | a struct |
| `variant`, `union` | a struct with a class method for each case. `case problem.kind`, with `in Problem::Missing` and so on, is checked to be exhaustive |
| `enum`, `flags` | an enum |
| `resource` that is imported | a module to include in a class. Its `drop` is called when the component drops the last handle |
| `resource` that is exported | a class. Call `drop` when done, unless the object was given back to the component |
| `stream<T>`, `future<T>` | `Stream(T)`, `Future(T)`: to pass one, give a block that produces the values |
| `error-context` | `Awsm::Component::ErrorContext` |

`Ok`, `Err`, `Some`, `Stream` and `Future` are in `Awsm::Bindings`. Names that Crystal reserves or objects already have get an underscore, such as `end_` and `hash_`.

Functions to implement need the same parameter and return types as in the generated module. Constructors are named `new_file`, static functions `file_open`, and functions that set a property `set_size`. The host's `async` functions run on fibers of their own, so other calls proceed while they wait. Calls of a component's functions block the calling fiber only.

## Components in Crystal

A component for the same world, `src/lines.cr`:

```crystal
require "./bindings"

alias Files = App::Example::App::Files

class Lines
  include Awsm::Bindings
  include App::Guest

  def count_lines(path : String) : Ok(UInt32) | Err(String)
    case result = Files.open(path)
    in Err(Files::Problem)
      Err.new("cannot open #{path}")
    in Ok(Files::File)
      file = result.value
      count = file.read.count('\n'.ord)
      file.drop
      Ok.new(count.to_u32)
    end
  end
end

App.implement(Lines.new)
```

To compile it, Crystal needs a linker, a C library and compiler builtins for WebAssembly, which are in the [WASI SDK](https://github.com/WebAssembly/wasi-sdk/releases), and an adapter for the version of WASI that Crystal uses:

```bash
sdk=wasi-sdk-35.0-x86_64-linux # or arm64-linux, arm64-macos, x86_64-macos
curl -L https://github.com/WebAssembly/wasi-sdk/releases/download/wasi-sdk-35/$sdk.tar.gz | tar xz
curl -LO https://github.com/bytecodealliance/wasmtime/releases/download/v52.0.1/wasi_snapshot_preview1.reactor.wasm
```

[`awsm`](https://github.com/awsm-cr/awsm-cli) then makes a component of the module. `wasm-tools component new` cannot do that, since the names of functions in the module differ from what it expects.

```bash
awsm-bindgen --guest wit -o src/bindings.cr
PATH="$PWD/$sdk/bin:$PATH" crystal build src/lines.cr -o app.core.wasm --release --target wasm32-unknown-wasi -Dwithout_mt \
  --link-flags "-L$PWD/$sdk/share/wasi-sysroot/lib/wasm32-wasip1 $PWD/$sdk/lib/clang/23/lib/wasm32-unknown-wasip1/libclang_rt.builtins.a -z stack-size=1048576 --stack-first"
awsm component-new app.core.wasm --adapt=wasi_snapshot_preview1.reactor.wasm -o app.wasm
```

### What is generated for components

| | |
| --- | --- |
| `App::Example::App::Files` | an imported interface: its types and functions, and a class for each resource |
| `App.…` | functions that the world imports directly |
| `App::Exports::…::Guest` | the functions of an exported interface, to include in a class. Pass an instance to `App::Exports::….implement` at the top level of the program |
| `App::Guest`, `App.implement` | the same for functions that the world exports directly |

Types and names are the same as for hosts, except:

- Call `drop` on a resource that is imported, unless it was passed on. Nothing else does.
- A resource that is exported is a module to include in a class. Its `drop` is called when the last handle is dropped.
- Always read a `Stream` or `Future` to its end, `close` it, or pass it on. To make one, give a block that returns the next elements each time it is called. `Awsm::Bindings::ErrorContext` has to be dropped, too.
- `async` functions are called like others, and return when the result is there.

### Limits

Crystal's support for WebAssembly is incomplete, so for now:

- **Memory is never freed**, apart from that for passing values, as there is no garbage collector. Use an instance for a limited number of calls.
- **Exceptions end the instance.** `raise` prints the message and traps, and `rescue` and `ensure` do nothing. Return an `Err` instead.
- There are no fibers. Blocks given to `spawn` never run, and `sleep` traps. While a function waits, other calls of the component wait as well. Streams and futures that a component provides continue whenever it waits for something, and after `async` functions have returned.
- Functions that are not `async` in WIT cannot wait. If one calls an `async` import that does not return at once, the instance traps. Streams and futures that it returns only continue during the next call of an `async` function.
- A component cannot lend out its own resources, which would need a `borrow` in what it returns or passes to an import. This raises.
- `Regex` needs a build of PCRE2 for WebAssembly.

## Command

```text
awsm-bindgen [options] PATH

-w, --world=WORLD      The world, unless there is only one
-g, --guest            Generate bindings for a component, instead of a host
-m, --module=NAME      The Crystal module, instead of one named after the world
-o, --output=FILE      Write to the file instead of standard output
-d, --dependency=PATH  Another WIT package that PATH refers to
    --external=NAMES   What something else provides to the linker of the host:
                       interfaces, packages or namespaces, such as wasi
    --features=NAMES   Include definitions that are @unstable
```

`PATH` is a WIT file, a directory with WIT files and dependencies in `deps`, or a component. In a program, `Awsm::Bindgen.generate` does the same.

## Conformance

On every push, bindings are generated for the packages that wit-bindgen is tested with and for WASI 0.2 and 0.3, compiled, and linked with components for these worlds. Components written in Rust pass values of every type in both directions.

Bindings for components are generated for the same packages, and each is compiled to a valid component. Components written in Crystal have to pass the same specs as those in Rust, and exchange values of every type with those and with each other, in wasmtime and in awsm. The example above is compiled and run. See [`conformance/`](conformance/README.md).

## Development

```bash
crystal spec
crystal spec -Dmt
crystal tool format --check
```

## License

MIT, see [LICENSE](LICENSE).

# awsm-bindgen

[![CI](https://github.com/awsm-cr/awsm-bindgen/actions/workflows/ci.yml/badge.svg)](https://github.com/awsm-cr/awsm-bindgen/actions/workflows/ci.yml)

Generates typed Crystal code for programs that run WebAssembly components with [`awsm-component-runtime`](https://github.com/awsm-cr/awsm-component-runtime). From a [WIT](https://github.com/awsm-cr/awsm-wit) world, it makes modules to implement what components import, and classes to call what they export.

Bindings are for hosts only. Components themselves cannot be written in Crystal yet.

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

Then implement the imports and call the exports:

```crystal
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

component = Awsm::Component.load(File.read("app.wasm").to_slice)
app = App.instantiate(Awsm::Component::Store.new, linker, component)
app.count_lines("README.md") # => Awsm::Bindings::Ok(UInt32)(@value=137)
```

## What is generated

One module, named after the world or by `--module`:

| | |
| --- | --- |
| `App::Example::App::Files` | an imported interface: its types, `Host` with the functions to implement, a module for each resource, and `link` |
| `App::Host`, `App.link` | the same for functions that the world imports directly. `App.link` also defines interfaces that only have types, so always call it |
| `App::Exports::…` | exported interfaces, with a class for each resource |
| `App.instantiate` | checks that a component fits the world, and returns an `App::Instance` with a method for each exported function and interface |

`link` takes the host, or a block that chooses one for each call. The bindings use an ordinary `Linker`, so interfaces can also come from elsewhere, such as WASI from [`awsm-wasi`](https://github.com/awsm-cr/awsm-wasi). Resources of such interfaces have other types than those in the bindings, though: functions of the world that use them cannot be called through the bindings.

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

## Command

```text
awsm-bindgen [options] PATH

-w, --world=WORLD      The world, unless there is only one
-m, --module=NAME      The Crystal module, instead of one named after the world
-o, --output=FILE      Write to the file instead of standard output
-d, --dependency=PATH  Another WIT package that PATH refers to
    --features=NAMES   Include definitions that are @unstable
```

`PATH` is a WIT file, a directory with WIT files and dependencies in `deps`, or a component. In a program, `Awsm::Bindgen.generate` does the same.

## Conformance

On every push, bindings are generated for the packages that wit-bindgen is tested with and for WASI 0.2 and 0.3, compiled, and linked with components for these worlds. Components written in Rust pass values of every type in both directions. See [`conformance/`](conformance/README.md).

## Development

```bash
crystal spec
crystal spec -Dmt
crystal tool format --check
```

## License

MIT, see [LICENSE](LICENSE).

# awsm-bindgen

[![CI](https://github.com/awsm-cr/awsm-bindgen/actions/workflows/ci.yml/badge.svg)](https://github.com/awsm-cr/awsm-bindgen/actions/workflows/ci.yml)

Generates typed Crystal code from a [WIT](https://github.com/awsm-cr/awsm-wit) world, for either side of it:

- Programs that run WebAssembly components with [`awsm-component-runtime`](https://github.com/awsm-cr/awsm-component-runtime) get modules to implement what a component imports, and classes to call what it exports.
- [Components written in Crystal](#components-in-crystal) get functions to call what they import, and modules to implement what they export. This works with limits, which come from Crystal's support for WebAssembly.

```yaml
dependencies:
  awsm-bindgen:
    github: awsm-cr/awsm-bindgen
    version: ~> 0.1.0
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

Functions to implement that are not `async` and pass no resources, streams, futures or `error-context`s are fast enough to be called very often: their arguments and results are only copied between Crystal's types and the component's memory.

### Components that export only some interfaces

`App.instantiate` requires all that the world exports. A host with optional interfaces, such as one for plugins, instantiates with the linker and asks for each:

```crystal
instance = linker.instantiate(store, component)
if files = App::Exports::Example::App::Files.from?(instance, component)
  files.open("README.md")
end
```

It is nil if the component does not export the interface, and raises `Awsm::Component::LinkError` if what it exports has other types.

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

`awsm-bindgen build` compiles it to a component:

```bash
awsm-bindgen --guest wit -o src/bindings.cr
awsm-bindgen build src/lines.cr -o app.wasm --release
```

This needs Crystal 1.22 or newer, and what Crystal lacks for WebAssembly, which is downloaded once: the compiler, linker and C library of the [WASI SDK](https://github.com/WebAssembly/wasi-sdk), and an adapter for the version of WASI that Crystal uses, from [wasmtime](https://github.com/bytecodealliance/wasmtime). Programs that use `Regex` also get [PCRE2](https://github.com/PCRE2Project/pcre2), which is compiled once. These are pinned releases whose hashes are checked. They are kept in `~/.cache/awsm-bindgen`, or in `AWSM_BINDGEN_TOOLS`.

Programs without a world can be built, too. With `require "awsm-bindgen/runtime"`, the component runs like any other program, as in `awsm run app.wasm`.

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
- `async` functions are called like others, and return when the result is there. Strings and lists are not copied: another fiber must not change them until then.
- An exception that a function does not rescue is printed and ends the instance, as the host cannot rescue it. Return an `Err` instead.

### Fibers, exceptions and memory

Exceptions, fibers and garbage collection work as in other Crystal programs, on any engine with WebAssembly 3.0. Nothing has to be enabled for them.

- Each call of an `async` function has a fiber of its own, so calls proceed while others wait. `spawn`, `sleep`, `Channel` and `select` work in them. Fibers continue after the function has returned; the host is told that the call goes on for as long as they wait for something from outside.
- Functions that are not `async` can use fibers, too, and wait for them and for time to pass. But the Component Model does not let them wait for the host: an `async` import or a stream that is not ready raises `Awsm::Bindings::WouldBlockError`. Fibers that are left when they return continue during the next call.
- Fibers of `async` functions sleep by means of `wasi:clocks@0.3.0`, which becomes an import if a program does that.

WebAssembly has no way to look into running functions or to switch between them. So `awsm-bindgen build` changes the functions in which a fiber may have to wait or garbage may be collected: they can save their variables in memory, return, and continue later. Garbage is only collected in loops that allocate memory, in recursive functions that do, and where functions that the host calls begin. Code that only leads to an exception does not count. All other functions stay as they are, and loops in changed functions that need none of this are moved to functions of their own, so they are as fast as without it. What remains is a check in each round of a loop that allocates, and one at the start of changed functions. It is noticeable where these do little else.

### Sockets, pipes and processes

`TCPSocket`, `TCPServer`, `UDPSocket`, `Socket::Addrinfo`, and with them `HTTP::Client` and `HTTP::Server`, use the network of the host through `wasi:sockets`. A fiber that waits for a socket lets the others run, so a program can serve and send requests at once:

```crystal
require "awsm-bindgen/runtime"
require "http"

server = HTTP::Server.new { |context| context.response.print "Hello!" }
address = server.bind_tcp("127.0.0.1", 0)
spawn { server.listen }
puts HTTP::Client.get("http://#{address}").body
```

- Only programs that require `socket`, which `http` does, can import `wasi:sockets`. The version is 0.3 if the world exports `async` functions, and else 0.2.
- The host has to allow it, as with `awsm run --allow-network app.wasm` or `wasmtime run -S inherit-network,allow-ip-name-lookup app.wasm`. Otherwise there is a `Socket::Error` or `Socket::Addrinfo::Error` that says so.
- In a world with `async` exports, functions that are not `async` cannot wait for sockets, as for anything else of the host: this raises `Awsm::Bindings::WouldBlockError`.
- WASI has no TLS, so requests to `https` need a library for it. It has no UNIX sockets either (but `UNIXSocket.pair` works, in memory), no broadcasts, multicast groups, `SO_LINGER`, `SO_REUSEPORT`, or interfaces of the network. Sockets for IPv6 do not get IPv4. Using what does not exist raises a `Socket::Error`. Services have to be numbers, or well-known names such as `http`.

`IO.pipe` connects fibers of the program, in memory. It blocks and closes as elsewhere.

WebAssembly has no way to start other programs. `Process.run`, `Process.new`, `Process.exec` and `` `ls` `` compile, but raise a `File::Error` whose `os_error` is `Errno::ENOSYS`. A program can send signals to itself and handle them with `Process.on_terminate` or `Signal#trap`; nothing else sends any. Its `Process.pid` is 1. `exit` and `at_exit` work, but WASI only tells the host whether the status is 0.

### Limits

- Fibers have a stack of 256 KiB, or what `-Dfiber_stack=BYTES` says. The main one, for functions that are not `async`, has 1 MiB.
- Garbage of code without loops or recursion stays until the next place where it can be collected, so memory can grow by that much. The same is true for what is allocated in a `drop`, or while a constant or class variable is initialized that a function without any such place uses first.
- An object is garbage as soon as nothing will use it any more, even if a variable that refers to it still exists. So its `finalize` can be called, and a `WeakRef` to it become empty, before the end of the method.
- No fiber can wait in the `drop` of a resource, or while a constant or class variable is initialized. This ends the instance.
- There are no backtraces or threads, no other processes, and no copies of file descriptors, as `IO::FileDescriptor#reopen` makes them.
- C libraries other than PCRE2 have to be built for WebAssembly and passed with `--link-flags`, as in `--link-flags='-L lib -lz'`. Crystal's standard library needs OpenSSL for `Digest`, zlib for `Compress`, GMP for `Big`, libyaml and libxml2.
- A component can pass on what it borrowed, and lend what it owns, of a resource that it imports, but not of one that it exports. See [below](#passing-on-resources-that-a-component-exports).
- The Component Model does not allow a `borrow` in results, streams and futures. Such WIT is rejected.

### Passing on resources that a component exports

An import can never take or return a resource that the component itself exports, neither as `borrow` nor to own. This is not a limit of WIT or `awsm-bindgen`: the binary format has no valid component that does it. The type of an import may only refer to resources that are imported, since imports have to exist before the component, and its resources do not exist before it does. A WIT interface that is both imported and exported therefore contains two different resources of the same name. Two designs do the same:

- **Let others ask.** Whoever needs the resource gets it from an export and gives it back to one:

  ```wit
  interface work {
    resource job {
      input: func() -> u32;
      complete: func(output: u32);
    }
    jobs: async func(count: u32) -> stream<job>;
    finish: func(job: job) -> u32;
  }
  ```

  `jobs` hands over jobs when there are any, so this also replaces calls from inside. In Crystal, `finish` gets the object that was put into the stream. [`worker.cr`](conformance/guests/worker.cr) and [`boss.cr`](conformance/guests/boss.cr) are the two sides, and are tested.
- **Let someone else make the resource.** If the host or a third component implements the interface with the resource, it is an import for everyone, and can be lent and passed on in every direction.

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

awsm-bindgen build [options] SOURCE...

-o, --output=FILE      Where to write the component
-r, --release          Optimize
-D, --define=FLAG      Define a compile-time flag
    --error-trace      Show the full trace of compile-time errors
    --link-flags=FLAGS More arguments for the linker, such as for libraries
    --core             Write the core module instead of a component
```

`PATH` is a WIT file, a directory with WIT files and dependencies in `deps`, or a component. In a program, `Awsm::Bindgen.generate` does the same as the first command.

## Conformance

On every push, bindings are generated for the packages that wit-bindgen is tested with and for WASI 0.2 and 0.3, compiled, and linked with components for these worlds. Components written in Rust pass values of every type in both directions.

Bindings for components are generated for the same packages, and each is compiled to a valid component. Components written in Crystal have to pass the same specs as those in Rust, and exchange values of every type with those and with each other, in wasmtime and in awsm. So do 7,861 examples of the specs of Crystal's own standard library, of which 30 need something that WASI or the C library lacks. Programs that use sockets run in both, too. The examples above are compiled and run. See [`conformance/`](conformance/README.md).

## Development

```bash
crystal spec
crystal spec -Dmt
crystal tool format --check
```

## License

MIT, see [LICENSE](LICENSE).

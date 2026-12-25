require "digest/sha256"
require "file_utils"
require "http/client"

module Awsm::Bindgen
  # Raised when a component cannot be built.
  class BuildError < Exception
  end

  # :nodoc:
  # What it takes to compile Crystal to WebAssembly besides Crystal itself.
  #
  # Releases of these are downloaded when they are needed for the first time. Their
  # hashes are known, so that they cannot be anything else.
  class Tools
    private record Release, name : String, url : String, digest : String

    private SDK = "https://github.com/WebAssembly/wasi-sdk/releases/download/wasi-sdk-35/wasi-sdk-35.0-"

    # The WASI SDK by system. It has a compiler for LLVM IR and C, a linker and a C
    # library.
    private SDKS = {
      "arm64-linux"  => "9f80f1cf1a9fcbcd205a9ac1f0a73b3e979b1f21a91838969429a4fd6401c76d",
      "arm64-macos"  => "257b6c4cf1fa06006418c59e7c53a5ccf7d7020a8f18698ddef5550c17db3109",
      "x86_64-linux" => "92848e3c1e3ba924d88489232ab916af7e7ff143ae9dd5f0e437ee0ba4e88d72",
      "x86_64-macos" => "6499bc021cfe4d9130505ea54e3fa2334c994db8839051fb400eefbbe55f3b52",
    }

    private WASMTIME = "https://github.com/bytecodealliance/wasmtime/releases/download/v52.0.1/wasi_snapshot_preview1."

    # Modules that implement the version of WASI that the C library uses by means of
    # the one for components.
    private ADAPTERS = {
      "reactor" => "9032d5cc47f31ddeeba5bea0ec40586e2757ff80a04c3e4f6deca95f7b93d57f",
      "command" => "e4ce74157b24d8cfee1c110bf43fa4b036c61483796f7fe6311d42bd818128a6",
    }

    # `directory` is where tools are kept, and `log` is told what is downloaded.
    def initialize(@directory : String = Tools.default_directory, @log : IO = STDERR)
    end

    def self.default_directory : String
      ENV["AWSM_BINDGEN_TOOLS"]?.presence || File.join(ENV["XDG_CACHE_HOME"]?.presence || Path.home.join(".cache").to_s, "awsm-bindgen")
    end

    # The directory of the WASI SDK.
    getter sdk : String do
      system = {{ (flag?(:aarch64) ? "arm64" : flag?(:x86_64) ? "x86_64" : "other") + (flag?(:darwin) ? "-macos" : flag?(:linux) ? "-linux" : "-other") }}
      digest = SDKS[system]? || raise BuildError.new("there is no WASI SDK for this system")
      unpack(Release.new("wasi-sdk-35", "#{SDK}#{system}.tar.gz", digest))
    end

    # A program of the WASI SDK.
    def program(name : String) : String
      File.join(sdk, "bin", name)
    end

    # The library with what compiled code needs that WebAssembly has no
    # instructions for.
    def builtins : String
      path = File.join("lib", "wasm32-unknown-wasip1", "libclang_rt.builtins.a")
      Dir.glob(File.join(sdk, "lib", "clang", "*", path)).first? || raise BuildError.new("the WASI SDK in #{sdk} has no #{path}")
    end

    # The directory of the C library.
    def libraries : String
      File.join(sdk, "share", "wasi-sysroot", "lib", "wasm32-wasip1")
    end

    # The path of the adapter for a `reactor`, which only has functions that a host
    # calls, or a `command`, which is a program.
    def adapter(kind : String) : String
      name = "wasi_snapshot_preview1.#{kind}-52.wasm"
      fetch(Release.new(name, "#{WASMTIME}#{kind}.wasm", ADAPTERS[kind])) { |file, target| File.rename(file, target) }
    end

    # Returns the only directory in an archive.
    private def unpack(release : Release) : String
      directory = fetch(release) do |file, target|
        Dir.mkdir(target)
        status = Process.run("tar", {"-xzf", file, "-C", target}, error: @log)
        raise BuildError.new("cannot unpack #{release.url}") unless status.success?
      end
      File.join(directory, Dir.children(directory).first)
    end

    # Returns the path of what the block makes of a downloaded file. That happens in
    # another place first, so that nothing incomplete is used, even when several
    # programs do this at the same time.
    private def fetch(release : Release, & : String, String ->) : String
      target = File.join(@directory, "#{release.name}-#{release.digest[0, 12]}")
      return target if File.exists?(target)
      Dir.mkdir_p(@directory)
      partial = File.tempname("partial", dir: @directory)
      Dir.mkdir(partial)
      begin
        file = File.join(partial, "download")
        download(release, file)
        result = File.join(partial, "result")
        yield file, result
        begin
          File.rename(result, target)
        rescue error : File::Error
          raise error unless File.exists?(target)
        end
      ensure
        FileUtils.rm_rf(partial)
      end
      target
    end

    private def download(release : Release, path : String) : Nil
      @log.puts "Downloading #{release.url}"
      3.times do |attempt|
        # Networks fail at times.
        sleep attempt.seconds
        File.open(path, "w") { |file| get(release.url, file) }
        break
      rescue error : IO::Error
        raise BuildError.new("cannot download #{release.url}: #{error.message}") if attempt == 2
      end
      digest = Digest::SHA256.new.file(path).hexfinal
      return if digest == release.digest
      raise BuildError.new("#{release.url} has the hash #{digest} instead of #{release.digest}")
    end

    # Follows redirects, which is where GitHub has files of releases.
    private def get(url : String, file : File, redirects : Int32 = 5) : Nil
      location = HTTP::Client.get(url) do |response|
        if response.success?
          IO.copy(response.body_io, file)
          return
        end
        response.headers["Location"]? if response.status.redirection?
      end
      raise IO::Error.new("the server does not have it") if location.nil? || redirects == 0
      get(URI.parse(url).resolve(location).to_s, file, redirects - 1)
    end
  end
end

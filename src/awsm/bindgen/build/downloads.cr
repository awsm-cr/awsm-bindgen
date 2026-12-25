require "digest/sha256"
require "file_utils"
require "http/client"

module Awsm::Bindgen
  # Raised when a component cannot be built.
  class BuildError < Exception
  end

  # :nodoc:
  # Releases of other projects, which are downloaded when they are needed for the first
  # time. Their hashes are known, so that they cannot be anything else.
  class Downloads
    record Release, name : String, url : String, digest : String

    # More than any of these files has.
    private MAX_SIZE = 1_i64 << 30

    # `directory` is where they are kept, and `log` is told what is downloaded.
    def initialize(@directory : String, @log : IO)
    end

    # Returns the only directory in an archive.
    def unpack(release : Release) : String
      directory = fetch(release) do |file, target|
        extract(release, file, target)
      end
      File.join(directory, Dir.children(directory).first)
    end

    # Unpacks an archive, which is in `file`, to the directory `target`.
    def extract(release : Release, file : String, target : String) : Nil
      Dir.mkdir(target)
      status = Process.run("tar", {"-xf", file, "-C", target}, error: @log)
      raise BuildError.new("cannot unpack #{release.url}") unless status.success?
    end

    # Returns the path of what the block makes of a downloaded file. That happens in
    # another place first, so that nothing incomplete is used, even when several
    # programs do this at the same time. `variant` is for what else that depends on.
    def fetch(release : Release, variant : String = "", & : String, String ->) : String
      target = File.join(@directory, "#{release.name}-#{release.digest[0, 12]}#{variant}")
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
      rescue error : IO::Error | OpenSSL::Error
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
          # Whoever answers must not be able to fill the disk.
          raise IO::Error.new("it is too large") if IO.copy(response.body_io, file, MAX_SIZE) == MAX_SIZE
          return
        end
        response.headers["Location"]? if response.status.redirection?
      end
      raise IO::Error.new("the server does not have it") if location.nil? || redirects == 0
      get(URI.parse(url).resolve(location).to_s, file, redirects - 1)
    end
  end
end

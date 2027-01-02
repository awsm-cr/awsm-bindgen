module Awsm::Bindgen
  # :nodoc:
  # Collects lines of Crystal code with the indentation and the blank lines that
  # `crystal tool format` leaves alone.
  class Output
    @depth = 0
    @blank = false
    @empty = true

    # Creates an `Output` writer targeting *io*.
    def initialize(@io : IO)
    end

    # Writes *text* at the current indentation level, emitting a pending blank
    # line first if `#gap` was requested.
    def line(text : String) : Nil
      @io << '\n' if @blank
      @blank = false
      @empty = false
      @depth.times { @io << "  " }
      @io << text << '\n'
    end

    # Writes a line of a string, which must not be indented.
    def raw(text : String) : Nil
      @io << text << '\n'
    end

    # Separates what follows by a blank line, unless a block has just begun.
    def gap : Nil
      @blank = !@empty
    end

    # Writes *header*, indents for the duration of the block, and closes it with
    # `end`.
    def block(header : String, & : ->) : Nil
      line(header)
      @depth += 1
      @empty = true
      yield
      @depth -= 1
      @blank = false
      @empty = false
      line("end")
    end

    # Writes a header with lines that belong to it, such as `when` in a `case`.
    def section(header : String, & : ->) : Nil
      line(header)
      @depth += 1
      yield
      @depth -= 1
    end

    # Like `#block`, for a definition that is set apart from others.
    def definition(header : String, & : ->) : Nil
      block(header) { yield }
      gap
    end

    # Writes lines whose second parts start in the same column.
    def table(rows : Array({String, String})) : Nil
      width = rows.max_of? { |left, _| left.size } || 0
      rows.each { |left, right| line("#{left.ljust(width)} #{right}".rstrip) }
    end

    # Writes a comment. Text of others cannot get out of it.
    def comment(text : String) : Nil
      text.each_line do |line|
        line = line.gsub(/[[:cntrl:]]+/, " ").rstrip
        line(line.empty? ? "#" : "# #{line}")
      end
    end

    # Writes the documentation of a WIT definition.
    def docs(metadata : Component::WIT::Metadata) : Nil
      docs(metadata.docs, metadata.deprecated)
    end

    # Writes documentation comments from *text* and an optional *deprecated*
    # version string, escaping leading Crystal doc directives.
    def docs(text : String?, deprecated : String? = nil) : Nil
      # Crystal gives a meaning to some first lines.
      comment(text.lstrip.sub(/\A:(\w+):/, "\\1:")) if text && !text.blank?
      return unless deprecated
      line("#") if text && !text.blank?
      comment("DEPRECATED: since version #{deprecated}")
    end
  end
end

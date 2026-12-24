require "awsm-wit"

module Awsm::Bindgen
  # Naming and identifier conversion utilities translating WIT kebab-case names
  # into idiomatic, keyword-safe Crystal identifiers.
  #
  # ```
  # Awsm::Bindgen::Naming.to_type_name("http-status") # => "HttpStatus"
  # Awsm::Bindgen::Naming.to_method_name("get-user")  # => "get_user"
  # Awsm::Bindgen::Naming.to_method_name("type")      # => "type_"
  # Awsm::Bindgen::Naming.to_enum_member("not-found") # => "NOT_FOUND"
  # Awsm::Bindgen::Naming.to_file_name("http-types")  # => "http_types.cr"
  # ```
  module Naming
    # Set of Crystal reserved keywords that must be escaped when used as
    # method, parameter, or field identifiers.
    #
    # ```
    # Awsm::Bindgen::Naming::RESERVED_KEYWORDS.includes?("type") # => true
    # ```
    RESERVED_KEYWORDS = Set{
      "abstract", "alias", "annotation", "as", "as?", "asm", "begin", "break",
      "case", "class", "def", "do", "else", "elsif", "end", "ensure", "enum",
      "extend", "false", "for", "fun", "if", "in", "include", "instance_sizeof",
      "is_a?", "lib", "macro", "module", "next", "nil", "nil?", "of", "offsetof",
      "out", "pointerof", "private", "protected", "require", "rescue",
      "responds_to?", "return", "select", "self", "sizeof", "struct", "super",
      "then", "true", "type", "typeof", "uninitialized", "union", "unless",
      "until", "verbatim", "when", "while", "with", "yield",
    }

    # Converts a WIT identifier (typically kebab-case) into a Crystal `PascalCase`
    # type or module name.
    #
    # Strips any leading WIT `%` escape prefix and splits on `-`, `_`, `:`, `/`,
    # and `.` boundaries.
    #
    # ```
    # Awsm::Bindgen::Naming.to_type_name("my-type")     # => "MyType"
    # Awsm::Bindgen::Naming.to_type_name("http-status") # => "HttpStatus"
    # Awsm::Bindgen::Naming.to_type_name("%record")     # => "Record"
    # ```
    def self.to_type_name(wit_name : String) : String
      cleaned = strip_wit_escape(wit_name)
      parts = split_parts(cleaned)
      return "Unnamed" if parts.empty?

      result = parts.map(&.capitalize).join
      result = "T#{result}" if result[0]?.try(&.ascii_number?)
      result
    end

    # Converts a WIT identifier into a Crystal `snake_case` method, parameter,
    # or field name, appending `_` if the result is a Crystal reserved keyword.
    #
    # ```
    # Awsm::Bindgen::Naming.to_method_name("get-user") # => "get_user"
    # Awsm::Bindgen::Naming.to_method_name("type")     # => "type_"
    # Awsm::Bindgen::Naming.to_method_name("end")      # => "end_"
    # Awsm::Bindgen::Naming.to_method_name("begin")    # => "begin_"
    # Awsm::Bindgen::Naming.to_method_name("module")   # => "module_"
    # ```
    def self.to_method_name(wit_name : String) : String
      cleaned = strip_wit_escape(wit_name)
      parts = split_parts(cleaned)
      return "unnamed" if parts.empty?

      result = parts.map(&.downcase).join('_')
      result = "_#{result}" if result[0]?.try(&.ascii_number?)
      escape_keyword(result)
    end

    # Converts a WIT parameter name into a keyword-safe Crystal `snake_case`
    # parameter identifier.
    #
    # ```
    # Awsm::Bindgen::Naming.to_param_name("max-retries") # => "max_retries"
    # Awsm::Bindgen::Naming.to_param_name("class")       # => "class_"
    # ```
    def self.to_param_name(wit_name : String) : String
      to_method_name(wit_name)
    end

    # Converts a WIT record field name into a keyword-safe Crystal `snake_case`
    # getter and constructor parameter identifier.
    #
    # ```
    # Awsm::Bindgen::Naming.to_field_name("content-type") # => "content_type"
    # Awsm::Bindgen::Naming.to_field_name("type")         # => "type_"
    # ```
    def self.to_field_name(wit_name : String) : String
      to_method_name(wit_name)
    end

    # Converts a WIT enum case or flag name into a Crystal `SCREAMING_SNAKE_CASE`
    # enum constant name.
    #
    # ```
    # Awsm::Bindgen::Naming.to_enum_member("not-found")             # => "NOT_FOUND"
    # Awsm::Bindgen::Naming.to_enum_member("internal-server-error") # => "INTERNAL_SERVER_ERROR"
    # ```
    def self.to_enum_member(wit_name : String) : String
      cleaned = strip_wit_escape(wit_name)
      parts = split_parts(cleaned)
      return "UNNAMED" if parts.empty?

      result = parts.map(&.upcase).join('_')
      result = "V_#{result}" if result[0]?.try(&.ascii_number?)
      result
    end

    # Converts a WIT interface or world name into a relative Crystal filename
    # ending in `.cr`.
    #
    # ```
    # Awsm::Bindgen::Naming.to_file_name("http-types") # => "http_types.cr"
    # ```
    def self.to_file_name(wit_name : String) : String
      cleaned = strip_wit_escape(wit_name)
      parts = split_parts(cleaned)
      stem = parts.empty? ? "bindings" : parts.map(&.downcase).join('_')
      "#{stem}.cr"
    end

    # Converts a WIT `Package` declaration into a Crystal nested module path
    # (for example `wasi:http@0.2.0` -> `"Wasi::Http"`).
    #
    # ```
    # pkg = Awsm::Component::WIT::AST::Package.new("wasi", "http", "0.2.0")
    # Awsm::Bindgen::Naming.to_module_path(pkg) # => "Wasi::Http"
    # ```
    def self.to_module_path(package : Awsm::Component::WIT::AST::Package) : String
      "#{to_type_name(package.namespace)}::#{to_type_name(package.name)}"
    end

    # Escapes `identifier` by appending `_` when it matches a Crystal reserved
    # keyword in `RESERVED_KEYWORDS`.
    #
    # ```
    # Awsm::Bindgen::Naming.escape_keyword("module") # => "module_"
    # Awsm::Bindgen::Naming.escape_keyword("value")  # => "value"
    # ```
    def self.escape_keyword(identifier : String) : String
      RESERVED_KEYWORDS.includes?(identifier) ? "#{identifier}_" : identifier
    end

    private def self.strip_wit_escape(name : String) : String
      name.starts_with?('%') ? name[1..] : name
    end

    private def self.split_parts(name : String) : Array(String)
      # Handle package-qualified names like "wasi:http/types@0.2.0" by stripping @version
      base = name.split('@', 2).first
      base.split(/[-_:\/.]+/).reject(&.empty?)
    end
  end
end

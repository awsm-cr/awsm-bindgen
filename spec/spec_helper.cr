require "spec"
require "compiler/crystal/syntax"
require "../src/awsm-bindgen"

def assert_valid_crystal(code : String) : Crystal::ASTNode
  Crystal::Parser.parse(code)
end

require "./spec_helper"

alias WitAST = Awsm::Component::WIT::AST

describe Awsm::Bindgen::TypeMapper do
  mapper = Awsm::Bindgen::TypeMapper.new

  describe "#map_type" do
    it "maps all WIT primitives to Crystal primitives" do
      mapper.map_type(WitAST::PrimitiveType::Bool).should eq("Bool")
      mapper.map_type(WitAST::PrimitiveType::U8).should eq("UInt8")
      mapper.map_type(WitAST::PrimitiveType::U16).should eq("UInt16")
      mapper.map_type(WitAST::PrimitiveType::U32).should eq("UInt32")
      mapper.map_type(WitAST::PrimitiveType::U64).should eq("UInt64")
      mapper.map_type(WitAST::PrimitiveType::S8).should eq("Int8")
      mapper.map_type(WitAST::PrimitiveType::S16).should eq("Int16")
      mapper.map_type(WitAST::PrimitiveType::S32).should eq("Int32")
      mapper.map_type(WitAST::PrimitiveType::S64).should eq("Int64")
      mapper.map_type(WitAST::PrimitiveType::F32).should eq("Float32")
      mapper.map_type(WitAST::PrimitiveType::F64).should eq("Float64")
      mapper.map_type(WitAST::PrimitiveType::Char).should eq("Char")
      mapper.map_type(WitAST::PrimitiveType::String).should eq("String")
    end

    it "maps lists, bytes, options, results, and tuples" do
      mapper.map_type(WitAST::ListType.new(WitAST::PrimitiveType::U8)).should eq("Bytes")
      mapper.map_type(WitAST::ListType.new(WitAST::PrimitiveType::String)).should eq("Array(String)")
      mapper.map_type(WitAST::OptionType.new(WitAST::PrimitiveType::U32)).should eq("UInt32?")
      mapper.map_type(WitAST::ResultType.new(WitAST::PrimitiveType::String, WitAST::PrimitiveType::U32))
        .should eq("Awsm::Bindgen::Result(String, UInt32)")
      mapper.map_type(WitAST::ResultType.new(nil, WitAST::PrimitiveType::String))
        .should eq("Awsm::Bindgen::Result(Nil, String)")
      mapper.map_type(WitAST::ResultType.new(WitAST::PrimitiveType::Bool, nil))
        .should eq("Awsm::Bindgen::Result(Bool, Nil)")
      mapper.map_type(WitAST::ResultType.new(nil, nil))
        .should eq("Awsm::Bindgen::Result(Nil, Nil)")
      mapper.map_type(WitAST::TupleType.new([WitAST::PrimitiveType::U32, WitAST::PrimitiveType::String] of WitAST::Type))
        .should eq("{UInt32, String}")
    end

    it "maps WASI 0.3 async types and resource handles" do
      mapper.map_type(WitAST::StreamType.new(WitAST::PrimitiveType::U8))
        .should eq("Awsm::Bindgen::StreamHandle(UInt8)")
      mapper.map_type(WitAST::StreamType.new(nil))
        .should eq("Awsm::Bindgen::StreamHandle(Nil)")
      mapper.map_type(WitAST::FutureType.new(WitAST::PrimitiveType::String))
        .should eq("Awsm::Bindgen::FutureHandle(String)")
      mapper.map_type(WitAST::ErrorContextType.new)
        .should eq("Awsm::Bindgen::ErrorContextHandle")
      mapper.map_type(WitAST::OwnType.new("file-handle")).should eq("FileHandle")
      mapper.map_type(WitAST::BorrowType.new("file-handle")).should eq("FileHandle")
      mapper.map_type(WitAST::TypeRef.new("my-record")).should eq("MyRecord")
    end
  end

  describe "#encode_expr and #decode_expr" do
    it "resolves transitive type aliases to primitive codecs" do
      aliases = {
        "user-id"  => WitAST::PrimitiveType::U64.as(WitAST::Type),
        "owner-id" => WitAST::TypeRef.new("user-id").as(WitAST::Type),
      }
      alias_mapper = Awsm::Bindgen::TypeMapper.new(aliases)

      alias_mapper.map_type(WitAST::TypeRef.new("owner-id")).should eq("OwnerId")
      alias_mapper.encode_expr(WitAST::TypeRef.new("owner-id"), "id")
        .should eq("Awsm::Bindgen::ComponentValue.u64(id)")
      alias_mapper.decode_expr(WitAST::TypeRef.new("owner-id"), "val")
        .should eq("val.as_u64")
    end
  end
end

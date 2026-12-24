require "./spec_helper"

describe Awsm::Bindgen::Naming do
  describe ".to_type_name" do
    it "converts kebab-case to PascalCase" do
      Awsm::Bindgen::Naming.to_type_name("my-type").should eq("MyType")
      Awsm::Bindgen::Naming.to_type_name("http-status").should eq("HttpStatus")
      Awsm::Bindgen::Naming.to_type_name("get-user-by-id").should eq("GetUserById")
    end

    it "strips WIT % escapes and handles leading digits" do
      Awsm::Bindgen::Naming.to_type_name("%type").should eq("Type")
      Awsm::Bindgen::Naming.to_type_name("2d-point").should eq("T2dPoint")
    end
  end

  describe ".to_method_name" do
    it "converts kebab-case to snake_case" do
      Awsm::Bindgen::Naming.to_method_name("get-user").should eq("get_user")
      Awsm::Bindgen::Naming.to_method_name("http-status").should eq("http_status")
    end

    it "escapes Crystal reserved keywords" do
      Awsm::Bindgen::Naming.to_method_name("type").should eq("type_")
      Awsm::Bindgen::Naming.to_method_name("end").should eq("end_")
      Awsm::Bindgen::Naming.to_method_name("begin").should eq("begin_")
      Awsm::Bindgen::Naming.to_method_name("module").should eq("module_")
      Awsm::Bindgen::Naming.to_method_name("class").should eq("class_")
      Awsm::Bindgen::Naming.to_method_name("%return").should eq("return_")
    end
  end

  describe ".to_enum_member" do
    it "converts kebab-case to SCREAMING_SNAKE_CASE" do
      Awsm::Bindgen::Naming.to_enum_member("ok").should eq("OK")
      Awsm::Bindgen::Naming.to_enum_member("not-found").should eq("NOT_FOUND")
      Awsm::Bindgen::Naming.to_enum_member("internal-server-error").should eq("INTERNAL_SERVER_ERROR")
      Awsm::Bindgen::Naming.to_enum_member("404-error").should eq("V_404_ERROR")
    end
  end

  describe ".to_file_name" do
    it "converts WIT names to snake_case .cr filenames" do
      Awsm::Bindgen::Naming.to_file_name("http-types").should eq("http_types.cr")
      Awsm::Bindgen::Naming.to_file_name("greeter").should eq("greeter.cr")
    end
  end

  describe ".to_module_path" do
    it "converts WIT packages to Crystal module paths" do
      pkg = Awsm::Component::WIT::AST::Package.new("wasi", "http-proxy", "0.2.0")
      Awsm::Bindgen::Naming.to_module_path(pkg).should eq("Wasi::HttpProxy")
    end
  end
end

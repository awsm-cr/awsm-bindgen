# :nodoc:
module Crystal
  # :nodoc:
  # Runs a program that is not a component with a world of its own.
  def self.main(argc : Int32, argv : UInt8**) : Int32
    Awsm::Bindings::Runtime.enter { awsm_main(argc, argv) }
  end

  # :nodoc:
  # Runs `Crystal.main_user_code` with *argc* and *argv*, printing any unhandled exception and returning 1.
  @[NoInline]
  def self.awsm_main(argc : Int32, argv : UInt8**) : Int32
    main { main_user_code(argc, argv) }
  rescue error
    Crystal::System.print_exception "Unhandled exception", error
    1
  end
end

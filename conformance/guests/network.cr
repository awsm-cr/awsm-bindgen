# Does the same as `sockets.cr` in functions that a host calls.
require "./generated/network"
require "./network_checks"

class Checks
  include Network::Guest

  def check(arguments : Array(String)) : Array(String)
    NetworkChecks.run(arguments)
  end

  def check_now : Array(String)
    [NetworkChecks.failure { UDPSocket.new.receive }]
  end
end

Network.implement(Checks.new)

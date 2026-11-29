#######################################################################
# test_net_ping_icmp_unit.rb
#
# Unit tests for Net::Ping::ICMP that need no privilege and open no
# real socket. A fake socket replaces the one ICMP#ping would open.
#######################################################################
require 'test-unit'
require 'net/ping/icmp'

class TC_PingICMPUnit < Test::Unit::TestCase
  # Stands in for the ICMP socket. Replies are written into a pipe so that
  # select and recvfrom behave as they do on a real socket.
  class FakeSocket
    def self.build_reply(framing, id, seq)
      icmp = [0, 0, 0, id, seq].pack('C2n3') + ("\0" * 16)
      case framing
      when :ip_framed
        [0x45, 0, 0, 0, 0, 1, 0, 0, 0, 0].pack('C2nnnC2nNN') + icmp
      when :kernel_echo
        icmp
      end
    end

    def initialize(owner, framing:)
      @owner = owner
      @framing = framing
      @r, @w = IO.pipe
    end

    def to_io
      @r
    end

    def closed?
      @r.closed?
    end

    def close
      @r.close unless @r.closed?
      @w.close unless @w.closed?
    end

    def bind(sockaddr)
      raise @owner.script[:bind] if @owner.script[:bind]
      @owner.bound_addrs << sockaddr
      0
    end

    def send(msg, _flags, _sockaddr)
      raise @owner.script[:send] if @owner.script[:send]
      @owner.sent << msg
      unless @owner.script[:reply] == :none
        id, seq = msg.unpack('@4n2')
        @w.write(FakeSocket.build_reply(@framing, id, seq))
      end
      msg.bytesize
    end

    def recvfrom(len)
      [@r.readpartial(len), Addrinfo.ip('127.0.0.1')]
    end
  end

  # Net::Ping::ICMP with the socket and the name lookup replaced.
  class RecordingICMP < Net::Ping::ICMP
    attr_reader :calls, :sockets, :bound_addrs, :sent
    attr_accessor :script

    private

    def new_icmp_socket(type)
      calls << type
      error = (script[:open] || {})[type]
      raise error if error
      socket = FakeSocket.new(self, framing: :ip_framed)
      sockets << socket
      socket
    end

    def resolve_ipv4(_host)
      raise script[:resolve] if script[:resolve]
      Socket.pack_sockaddr_in(0, '127.0.0.1')
    end
  end

  # ICMP.new still checks privileges, so build the object without it.
  def build(script = {})
    icmp = RecordingICMP.allocate
    {
      :@host => '127.0.0.1', :@port => nil, :@timeout => 0.5,
      :@exception => nil, :@warning => nil, :@duration => nil,
      :@seq => 0, :@bind_host => nil, :@bind_port => 0, :@ping_id => 0x4242,
      :@calls => [], :@sockets => [], :@bound_addrs => [], :@sent => [],
      :@script => { reply: :echo }.merge(script)
    }.each { |name, value| icmp.instance_variable_set(name, value) }
    icmp.data_size = 56
    icmp
  end

  def assert_failed_with(icmp, klass)
    result = nil
    assert_nothing_raised { result = icmp.ping }
    assert_same(false, result)
    assert_kind_of(klass, icmp.exception)
    assert_nil(icmp.duration)
    assert_true(icmp.sockets.last.closed?) unless icmp.sockets.empty?
  end

  test "ping returns a float on success" do
    icmp = build
    assert_kind_of(Float, icmp.ping)
    assert_kind_of(Float, icmp.duration)
    assert_nil(icmp.exception)
    assert_true(icmp.sockets.last.closed?)
  end

  test "ping stores the error when the host does not resolve" do
    assert_failed_with(build(resolve: SocketError.new('no such host')), SocketError)
  end

  test "ping stores the error when the socket cannot be opened" do
    icmp = build(open: { Socket::SOCK_RAW => Errno::EPERM.new })
    assert_failed_with(icmp, Errno::EPERM)
  end

  test "ping stores the error when bind fails" do
    icmp = build(bind: Errno::EADDRNOTAVAIL.new)
    icmp.bind('127.0.0.1')
    assert_failed_with(icmp, Errno::EADDRNOTAVAIL)
  end

  test "ping stores the error when send fails" do
    assert_failed_with(build(send: Errno::EACCES.new), Errno::EACCES)
  end

  test "ping returns false on a timeout" do
    assert_failed_with(build(reply: :none), Timeout::Error)
  end

  test "ping lets Interrupt propagate" do
    icmp = build(send: Interrupt.new)
    assert_raise(Interrupt) { icmp.ping }
  end
end

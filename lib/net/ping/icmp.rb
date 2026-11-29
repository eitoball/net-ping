require File.join(File.dirname(__FILE__), 'ping')

if File::ALT_SEPARATOR
  begin
    require 'win32/security'
  rescue LoadError => err
    warn "Elevated-privilege detection is unavailable (#{err.message}). Run `gem install win32-security` to enable it."
  end
end

# The Net module serves as a namespace only.
module Net

  # The Net::Ping::ICMP class encapsulates an icmp ping.
  class Ping::ICMP < Ping
    ICMP_ECHOREPLY = 0 # Echo reply
    ICMP_ECHO      = 8 # Echo request
    ICMP_SUBCODE   = 0

    # You cannot set or change the port value. A value of 0 is always
    # used internally for ICMP pings.
    #
    undef_method :port=

    # Returns the data size, i.e. number of bytes sent on the ping. The
    # default size is 56.
    #
    attr_reader :data_size

    # Creates and returns a new Ping::ICMP object.  This is similar to its
    # superclass constructor, but must be created with root privileges (on
    # UNIX systems), and the port value is ignored.
    #
    def initialize(host=nil, port=nil, timeout=5)
      begin
        # If we have cap2, but not are root, or have net_raw, raise an error
        require 'cap2'
        current_process = Cap2.process
        unless Process.euid == 0 \
          || current_process.permitted?(:net_raw) \
          && current_process.enabled?(:net_raw)
          raise StandardError, 'requires root privileges or setcap net_raw'
        end
      rescue LoadError
        # Without cap2, raise error if we are not root
        unless Process.euid == 0
          raise StandardError, 'requires root privileges or setcap net_raw'
        end
      end

      if File::ALT_SEPARATOR
        unless defined?(Win32::Security)
          raise LoadError, 'win32-security is required for elevated-privilege detection on Windows; run `gem install win32-security`'
        end

        unless Win32::Security.elevated_security?
          raise 'requires elevated security'
        end
      end

      @seq = 0
      @bind_port = 0
      @bind_host = nil
      @data_size = 56
      @data = ''

      0.upto(@data_size){ |n| @data << (n % 256).chr }

      @ping_id = (Thread.current.object_id ^ Process.pid) & 0xffff

      super(host, port, timeout)
      @port = nil # This value is not used in ICMP pings.
    end

    # Sets the number of bytes sent in the ping method.
    #
    def data_size=(size)
      @data_size = size
      @data = ''
      0.upto(size){ |n| @data << (n % 256).chr }
    end

    # Associates the local end of the socket connection with the given
    # +host+ and +port+. The default port is 0.
    #
    def bind(host, port = 0)
      @bind_host = host
      @bind_port = port
    end

    # Pings the +host+ specified in this method or in the constructor.
    # Returns the duration on success, and false otherwise; the reason for
    # a failure is stored in +exception+. If a host was not specified
    # either here or in the constructor, an ArgumentError is raised.
    # Exceptions outside StandardError, such as Interrupt, propagate.
    #
    def ping(host = @host)
      super(host)
      socket = nil
      success = false
      start_time = nil

      begin
        saddr = resolve_ipv4(host)
        socket = new_icmp_socket(Socket::SOCK_RAW)

        if @bind_host
          socket.bind(Socket.pack_sockaddr_in(@bind_port, @bind_host))
        end

        @seq = (@seq + 1) % 65536
        pstring = 'C2 n3 A' << @data_size.to_s
        timeout = @timeout

        checksum = 0
        msg = [ICMP_ECHO, ICMP_SUBCODE, checksum, @ping_id, @seq, @data].pack(pstring)

        checksum = checksum(msg)
        msg = [ICMP_ECHO, ICMP_SUBCODE, checksum, @ping_id, @seq, @data].pack(pstring)

        start_time = Time.now

        socket.send(msg, 0, saddr) # Send the message

        Timeout.timeout(@timeout){
          while true
            io_array = select([socket], nil, nil, timeout)

            raise Timeout::Error if io_array.nil? || io_array[0].empty?

            ping_id = nil
            seq = nil

            data = socket.recvfrom(1500).first
            type = data[20, 2].unpack('C2').first

            case type
              when ICMP_ECHOREPLY
                if data.length >= 28
                  ping_id, seq = data[24, 4].unpack('n3')
                end
              else
                if data.length > 56
                  ping_id, seq = data[52, 4].unpack('n3')
                end
            end

            if ping_id == @ping_id && seq == @seq && type == ICMP_ECHOREPLY
              success = true
              break
            end
          end
        }
      rescue StandardError, NotImplementedError => err
        @exception = err
      ensure
        socket.close if socket && !socket.closed?
      end

      # There is no duration if the ping failed
      success ? (@duration = Time.now - start_time) : false
    end

    private

    # Opens the ICMP socket. This is the only place a socket is created.
    #
    def new_icmp_socket(type)
      Socket.new(Socket::PF_INET, type, Socket::IPPROTO_ICMP)
    end

    # Returns a packed sockaddr_in, with port 0, for the first IPv4 address
    # of +host+. Raises SocketError if the name does not resolve.
    #
    def resolve_ipv4(host)
      Addrinfo.getaddrinfo(host, nil, Socket::AF_INET).first.to_sockaddr
    end

    # Perform a checksum on the message.  This is the sum of all the short
    # words and it folds the high order bits into the low order bits.
    #
    def checksum(msg)
      length    = msg.length
      num_short = length / 2
      check     = 0

      msg.unpack("n#{num_short}").each do |short|
        check += short
      end

      if length % 2 > 0
        check += msg[length-1, 1].unpack('C').first << 8
      end

      check = (check >> 16) + (check & 0xffff)
      return (~((check >> 16) + check) & 0xffff)
    end
  end
end

require 'socket'
require 'stringio'
require 'rack'

# Servers for Rack applications, all used the same way:
#
#   WebApp::Puma.new(9000).run app                # host defaults to 127.0.0.1
#   WebApp::FastCGI.new(9000).run app
#   WebApp::SCGI.new(9000, "localhost").run app
#   WebApp::HTTP.new(8080, "0.0.0.0").run app
#
# Puma is the production server. FastCGI, SCGI and HTTP are small home-made
# ones (one thread per connection, no keep-alive) meant to sit behind nginx.
#
# nginx side:
#   Puma, HTTP: location / { proxy_pass http://127.0.0.1:9000;
#                            proxy_set_header Host $host;
#                            proxy_set_header X-Forwarded-Proto $scheme; }
#   With Rack::Sendfile (run.rb), add to that location
#                            proxy_set_header X-Accel-Mapping /home/ciecet/media/=/_media/;
#               and next to it
#               location /_media/ { internal; alias /home/ciecet/media/; }
#   FastCGI:    location / { include fastcgi_params; fastcgi_pass 127.0.0.1:9000; }
#   SCGI:       location / { include scgi_params; scgi_pass 127.0.0.1:9000; }
module WebApp

class Puma
    def initialize port, host = "127.0.0.1", threads: 16
        @port = port
        @host = host
        @threads = threads
    end

    def run app
        require 'puma'
        require 'puma/configuration'
        require 'puma/launcher'
        conf = ::Puma::Configuration.new { |c|
            c.bind "tcp://#{@host}:#{@port}"
            c.threads 0, @threads
            c.app app

            # As in development, the default, Puma would answer a request
            # it can't parse with its own backtrace
            c.environment "production"

            # After stopping on a SIGTERM, Puma raises it again to die of
            # it. As process 1 of the container it can't, and would end
            # with 1, a failure to systemd.
            c.raise_exception_on_sigterm false
        }
        ::Puma::Launcher.new(conf).run
    end
end

# Common part of the servers below: accept loop, Rack env from CGI-style
# variables, and writing the response.
class ThreadedServer
    def initialize port, host = "127.0.0.1"
        @port = port
        @host = host
    end

    def run app
        server = TCPServer.new(@host, @port)
        $stderr.puts "#{self.class.name.split("::").last} server listening on #{@host}:#{@port}"
        loop {
            Thread.start(server.accept) { |socket|
                begin
                    serve socket, app
                rescue StandardError => e
                    $stderr.puts "#{e.class}: #{e.message}", *e.backtrace
                ensure
                    socket.close rescue nil
                end
            }
        }
    end

    private

    # Rack env from CGI-style variables (FastCGI and SCGI params).
    def cgi_env params, input
        env = params.dup
        (path, query) = (env["REQUEST_URI"] || env["DOCUMENT_URI"] || "/").split("?", 2)
        env["SCRIPT_NAME"] = ""
        env["PATH_INFO"] = path
        env["QUERY_STRING"] ||= query.to_s
        env["SERVER_NAME"] ||= "localhost"
        env["SERVER_PORT"] ||= "80"
        env["SERVER_PROTOCOL"] ||= "HTTP/1.0"
        %w(CONTENT_LENGTH CONTENT_TYPE).each { |k|
            env.delete(k) if env[k].to_s.empty?
            env.delete("HTTP_#{k}")
        }
        https = env["HTTPS"].to_s.downcase == "on" || env["REQUEST_SCHEME"] == "https"
        env["rack.url_scheme"] = https ? "https" : "http"
        env["rack.input"] = StringIO.new(input.b)
        env["rack.errors"] = $stderr
        env
    end

    # Calls the app and hands the serialized response to the block piece by
    # piece. style is :cgi ("Status: 200 OK") or :http ("HTTP/1.1 200 OK").
    def respond app, env, style
        head_sent = false
        status, headers, body = app.call(env)
        reason = Rack::Utils::HTTP_STATUS_CODES[status] || "Unknown"
        head = style == :http ?
            +"HTTP/1.1 #{status} #{reason}\r\n" :
            +"Status: #{status} #{reason}\r\n"
        headers.each { |k, vs|
            Array(vs).each { |v| head << "#{k}: #{v}\r\n" }
        }
        head << "connection: close\r\n" if style == :http
        head << "\r\n"
        yield head
        head_sent = true
        body.each { |chunk| yield chunk } unless env["REQUEST_METHOD"] == "HEAD"
    rescue StandardError => e
        $stderr.puts "#{e.class}: #{e.message}", *e.backtrace
        unless head_sent
            start = style == :http ? "HTTP/1.1 500 Internal Server Error" : "Status: 500 Internal Server Error"
            yield "#{start}\r\ncontent-type: text/plain\r\n\r\nInternal Server Error\n" rescue nil
        end
    ensure
        body.close if body.respond_to?(:close)
    end
end

# FastCGI responder: one request per connection, no multiplexing.
class FastCGI < ThreadedServer
    VERSION = 1
    BEGIN_REQUEST = 1
    END_REQUEST = 3
    PARAMS = 4
    STDIN = 5
    STDOUT = 6

    private

    def serve socket, app
        request = read_request(socket) or return    # closed without a request
        request_id, params, stdin = request
        env = cgi_env(params, stdin)
        respond(app, env, :cgi) { |data| write_stdout(socket, request_id, data) }
        write_record socket, STDOUT, request_id, ""
        write_record socket, END_REQUEST, request_id, [0, 0, 0, 0, 0].pack("NC4")
    end

    def read_request socket
        request_id = nil
        params = "".b
        body = "".b
        params_done = false
        loop do
            header = socket.read(8)
            return nil if header.nil? && request_id.nil?
            raise "Incomplete FastCGI record" unless header && header.bytesize == 8
            version, type, id, length, padding, = header.unpack("CCnnCC")
            raise "Unsupported FastCGI version #{version}" unless version == VERSION
            request_id ||= id
            content = length > 0 ? socket.read(length) : ""
            socket.read(padding) if padding > 0

            case type
            when BEGIN_REQUEST
                raise "FastCGI request IDs cannot be multiplexed" if request_id != id
            when PARAMS
                params_done = true if content.empty?
                params << content unless content.empty?
            when STDIN
                break if content.empty? && params_done
                body << content
            end
        end
        [request_id, decode_params(params), body]
    end

    def decode_params data
        env = {}
        offset = 0
        while offset < data.bytesize
            name_length, used = field_length(data, offset)
            offset += used
            value_length, used = field_length(data, offset)
            offset += used
            name = data.byteslice(offset, name_length)
            offset += name_length
            env[name] = data.byteslice(offset, value_length)
            offset += value_length
        end
        env
    end

    def field_length data, offset
        first = data.getbyte(offset)
        if first & 0x80 == 0
            [first, 1]
        else
            [data.byteslice(offset, 4).unpack1("N") & 0x7fffffff, 4]
        end
    end

    def write_stdout socket, request_id, data
        data = data.b
        offset = 0
        while offset < data.bytesize
            chunk = data.byteslice(offset, 65535)
            write_record socket, STDOUT, request_id, chunk
            offset += chunk.bytesize
        end
    end

    def write_record socket, type, request_id, content
        socket.write [VERSION, type, request_id, content.bytesize, 0, 0].pack("CCnnCC")
        socket.write content
    end
end

# SCGI: netstring-encoded headers, then the request body.
class SCGI < ThreadedServer
    private

    def serve socket, app
        length = socket.gets(":") or return     # closed without a request
        length = length.chomp(":")
        raise "Bad SCGI netstring length" unless length =~ /\A\d+\z/
        data = socket.read(length.to_i)
        raise "No trailing comma" unless socket.read(1) == ","
        fields = data.split("\0", -1)
        fields.pop
        params = Hash[*fields]
        input = socket.read(params["CONTENT_LENGTH"].to_i) || ""
        respond(app, cgi_env(params, input), :cgi) { |d| socket.write d }
    end
end

# Plain HTTP/1.x, one request per connection.
class HTTP < ThreadedServer
    private

    def serve socket, app
        line = socket.gets or return
        (method, target, protocol) = line.split
        env = {}
        while (l = socket.gets) && !(l = l.chomp).empty?
            (name, value) = l.split(":", 2)
            next unless value
            key = name.strip.upcase.tr("-", "_")
            key = "HTTP_#{key}" unless %w(CONTENT_TYPE CONTENT_LENGTH).include?(key)
            value = value.strip
            env[key] = env.key?(key) ? "#{env[key]}#{key == "HTTP_COOKIE" ? "; " : ", "}#{value}" : value
        end

        (path, query) = target.split("?", 2)
        (_, local_port, _, _) = socket.addr(:numeric)
        (_, remote_port, _, remote_addr) = socket.peeraddr(:numeric)
        input = env["CONTENT_LENGTH"].to_i > 0 ? socket.read(env["CONTENT_LENGTH"].to_i) : ""
        env.merge!(
            "REQUEST_METHOD" => method,
            "SCRIPT_NAME" => "",
            "PATH_INFO" => path,
            "QUERY_STRING" => query.to_s,
            "SERVER_NAME" => (env["HTTP_HOST"] || "localhost").sub(/:\d+\z/, ""),
            "SERVER_PORT" => local_port.to_s,
            "SERVER_PROTOCOL" => protocol || "HTTP/1.0",
            "REMOTE_ADDR" => remote_addr,
            "REMOTE_PORT" => remote_port.to_s,
            "rack.url_scheme" => "http",
            "rack.input" => StringIO.new(input.b),
            "rack.errors" => $stderr)
        respond(app, env, :http) { |d| socket.write d }
    end
end

end # module

require 'stringio'
require 'rack'
require_relative 'util'

# Minimal web framework on top of Rack.
#
# Applications are objects with `call(ctx)`. They read the request from ctx
# and answer with `ctx.reply status, "Name: value", ...` followed by writes
# to `ctx.io` (buffered), or by `ctx.stream body` for large or open-ended
# output (files, process output).
#
# WebApp::RackApp.new(app) turns such an application into a Rack
# application, so it runs on any Rack server: Puma, or those in handlers.rb.
module WebApp

# Private directory for state that must survive restarts (sessions, keys).
def self.state_dir
    ENV['WEBAPP_STATE_DIR'] || ::File.expand_path("~/.local/state/webapp")
end

# Raise these to answer with a client error page instead of a 500, e.g.
#   raise WebApp::NotFound, "no such file: #{path}"
# The message goes to the log only.
class HTTPError < StandardError
    def status = 500
end
class BadRequest < HTTPError
    def status = 400
end
class Forbidden < HTTPError
    def status = 403
end
class NotFound < HTTPError
    def status = 404
end
class BadGateway < HTTPError        # another server failed us
    def status = 502
end

class Context
    attr_reader :io, :env, :replied
    attr_reader :queries, :cookies, :vars

    HOP_BY_HOP = %w(connection keep-alive transfer-encoding)

    def initialize env
        @env = env
        @io = StringIO.new(String.new(encoding: Encoding::BINARY))
        @replied = false
        @status = nil
        @headers = {}
        @body = nil
        @vars = {}

        # name => string; the last one wins, names without "=" are left out
        @queries = Rack::Utils.parse_query(env["QUERY_STRING"].to_s).
            transform_values { |v| v.is_a?(Array) ? v.last : v }.compact
        @cookies = Rack::Request.new(env).cookies

        path = Rack::Utils.unescape_path(env['SCRIPT_NAME'].to_s + env['PATH_INFO'].to_s)
        @vars['APP_PATH'] = path.force_encoding("UTF-8").split("/") - ["", ".", ".."]
        @vars['BASE_PATH'] = []
        @vars['HOST_ADDR'] = env['HTTP_HOST'] || env['SERVER_NAME']   # Host only, as before
    end

    def content
        return @content if @content
        return unless env['CONTENT_LENGTH'].to_i > 0
        input = env['rack.input'] or return
        @content = input.read
    end

    # Ask this before changing anything: a page of another site can make the
    # browser send a request here, login cookie and all. Browsers name the
    # page's site in Origin with every request but GET and HEAD, so a plain
    # link never passes.
    def require_same_site
        origin = env['HTTP_ORIGIN'].to_s
        unless origin.sub(%r{\Ahttps?://}, "") == vars['HOST_ADDR']
            raise Forbidden, "#{env['REQUEST_METHOD']} from #{origin.inspect}"
        end
    end

    def reply status, *headers
        @status = status
        headers.flatten.each { |h|
            (name, value) = h.split(":", 2)
            name = name.strip.downcase
            next if HOP_BY_HOP.include?(name)
            value = value.to_s.strip
            @headers[name] = @headers.key?(name) ? [*@headers[name], value] : value
        }
        @replied = true
    end

    # Answer with body (responds to each; close is called when done)
    # instead of what was written to io.
    def stream body
        @body = body
    end

    # A line in the server log, where errors go too
    def log line
        (env['rack.errors'] || $stderr).puts line
    end

    def rack_response
        raise "No response from application" unless @replied
        return [@status, @headers, @body] if @body

        data = @io.string
        unless @status < 200 || @status == 204 || @status == 304
            @headers["content-length"] = data.bytesize.to_s
        end
        [@status, @headers, [data]]
    end
end

# Rack application wrapping a ctx application. Errors become a plain error
# page; the details go to the server log only.
class RackApp
    def initialize app
        @app = app
    end

    def call env
        ctx = begin
            Context.new(env)
        rescue ArgumentError => e       # malformed %-encoding in the query
            raise BadRequest, e.message
        end
        @app.call ctx
        ctx.rack_response
    rescue HTTPError => e
        log env, "#{e.status} #{e.message}"
        error_page e.status
    rescue StandardError => e
        log env, "#{e.class}: #{e.message}", *e.backtrace
        error_page 500
    end

    private

    def log env, *lines
        log = env['rack.errors'] || $stderr
        log.puts lines.join("\n")
        log.flush
    end

    def error_page status
        title = "#{status} #{Rack::Utils::HTTP_STATUS_CODES[status]}"
        [status, { "content-type" => "text/html" },
         ["<html><title>#{title}</title><body><h1>#{title}</h1></body></html>"]]
    end
end

# Streams the standard output of a shell command, optionally feeding input
# to its standard input. The command starts right away; close kills it if
# it is still running (e.g. the client went away).
class PipeBody
    CHUNK = 64 * 1024
    attr_reader :io

    def initialize cmd, input: nil, env: {}
        @io = IO.popen(env, cmd, "r+b", pgroup: true)
        # feed input in the background so a chatty command can't deadlock
        @feeder = Thread.new {
            begin
                @io.write input if input
            rescue IOError, SystemCallError
            ensure
                @io.close_write rescue nil
            end
        }
    end

    def each
        loop { yield @io.readpartial(CHUNK) }
    rescue EOFError
    end

    def close
        return if @io.closed?
        Process.kill("TERM", -@io.pid) rescue nil
        @feeder.join
        @io.close
    end
end

class Dump
    def call ctx
        ctx.reply 200, "Content-Type: text/html"
        ctx.io.puts %{
            <html><body>
            <h2>Environments</h2>
            #{ctx.env.map{|k,v|
                "<b>#{k.to_html}</b> = #{v.to_s.to_html}"
            }.join("<br>")}
            <h2>Queries</h2>
            #{ctx.queries.map{|k,v|
                "<b>#{k.to_html}</b> = #{v.to_html}"
            }.join("<br>")}
            <h2>Cookies</h2>
            #{ctx.cookies.map{|k,v|
                "<b>#{k.to_html}</b> = #{v.inspect.to_html}"
            }.join("<br>")}
            <h2>Variables</h2>
            #{ctx.vars.map{|k,v|
                "<b>#{k.to_html}</b> = #{v.inspect.to_html}"
            }.join("<br>")}
            </body></html>
        }.htrim
    end
end

class AppMap
    def initialize appmap
        @appmap = {}
        appmap.each {|k,v|
            @appmap[k.split("/") - [""]] = v
        }
    end

    def call ctx
        ap = ctx.vars['APP_PATH']
        bp = ctx.vars['BASE_PATH']
        @appmap.each { |k,v|
            next unless ap.first(k.size) == k

            ctx.vars['APP_PATH'] = ap.drop(k.size)
            ctx.vars['BASE_PATH'] = bp + k
            v.call ctx
            return
        }

        raise NotFound, "No application found for #{(bp+ap).join("/")}"
    end
end

# Runs a CGI program (e.g. a script) and relays its output.
#   "/cgi" => WebApp::CGI.new("/path/to/script.cgi")
class CGI
    def initialize cmd
        @exec = cmd
    end

    def call ctx
        env = ctx.env.select { |k, v| k =~ /\A[A-Z_]+\z/ && v.is_a?(String) }
        env['SCRIPT_NAME'] = "/" + ctx.vars['BASE_PATH'].join("/")
        env['PATH_INFO'] = ctx.vars['APP_PATH'].empty? ? "" : "/" + ctx.vars['APP_PATH'].join("/")
        env['GATEWAY_INTERFACE'] = "CGI/1.1"
        body = PipeBody.new(@exec, input: ctx.content, env: env)

        status = 200
        headers = []
        while (line = body.io.gets) && !(line = line.chomp).empty?
            if line =~ /\AStatus:\s*(\d+)/i
                status = $1.to_i
            else
                headers << line
            end
        end
        ctx.reply status, headers
        ctx.stream body
    end
end

# Sends one file through Rack::Files: Range, If-Modified-Since and
# Last-Modified included. mt overrides the content type.
class File
    FILES = Rack::Files.new(nil, { "cache-control" => "no-cache", "accept-ranges" => "bytes" })
    MIME_OVERRIDES = { ".m4a" => "audio/mp4" }    # Rack::Mime says audio/mp4a-latm

    def self.mime_type path
        ext = ::File.extname(path).downcase
        MIME_OVERRIDES[ext] || Rack::Mime.mime_type(ext, nil) ||
            IO.popen(["file", "-b", "--mime-type", "--", path], &:read).chomp[/\A\S+\z/] ||
            "application/octet-stream"
    end

    def initialize filepath, mt=nil
        raise NotFound, "File not found: #{filepath}" unless ::File.file?(filepath)
        @filepath = filepath
        @mimetype = mt || File.mime_type(filepath)
    end

    def call ctx
        status, headers, body = FILES.serving(Rack::Request.new(ctx.env), @filepath)
        unless headers["content-type"].to_s.start_with?("multipart/") || ![200, 206].include?(status)
            headers["content-type"] = @mimetype
        end
        ctx.reply status, headers.map { |k, v| "#{k}: #{v}" }
        ctx.stream body
    end
end

class Dir
    def initialize hbp
        @hostBasePath = ::File.realpath(hbp)
    end

    def call ctx
        ap = ctx.vars['APP_PATH']
        raise "APP_PATH was not determined." unless ap
        bp = ctx.vars['BASE_PATH']

        hostpath = ([@hostBasePath]+ap).join("/")
        urlpath = (bp+ap).join("/")

        unless ::File.directory?(hostpath)
            WebApp::File.new(hostpath).call ctx
            return
        end

        out = StringIO.new
        out << %(<html><head><title>#{urlpath.to_html}</title></head><body>)
        unless ap.empty?
            out << %(<a href="/#{::File.dirname(urlpath).to_http
                }">(Parent Directory)</a><br/>)
        end
        # no URL can have a name that is not UTF-8
        (::Dir.new(hostpath).sort - [".", ".."]).select(&:valid_encoding?).
                each { |e|
            out << %(<a href="/#{(urlpath+"/"+e).to_http
                }">#{e.to_html}</a><br/>)
        }
        out << %(</body></html>)

        ctx.reply 200, "Content-Type: text/html"
        ctx.io.puts out.string
    end
end

end # module

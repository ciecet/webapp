require 'openssl'
require 'securerandom'
require 'fileutils'
require 'rack'
require_relative 'webapp'

# Links that open one path without logging in, until they expire. Made for
# clients that don't have our login cookie, e.g. an external video player.
#
#   /media/movie.mp4?exp=1794100000&sig=<hmac>
#   /media/song.mp3?o=raw&exp=1794100000&sig=<hmac>
#
# The signature covers the path, the operation (o=) and the expiry, so a
# link can't be moved to another path, given another operation, or
# extended. Nothing is stored per link: the server keeps a single key in
# the state directory (link.key, created on first use). Replacing that key
# invalidates every link handed out so far.
module SignedLink
    TTL = 24 * 60 * 60

    @lock = Mutex.new

    module_function

    # Query string (without "?") for a link to path, which is the URL path
    # decoded and without the leading "/", e.g. "media/a b.mp4".
    def query path, op = nil, ttl: TTL
        exp = (Time.now.to_i + ttl).to_s
        [("o=#{op}" if op), "exp=#{exp}", "sig=#{sign(path, op, exp)}"].compact.join("&")
    end

    # If ctx carries a valid link for its own path, marks it as granted
    # (ctx.vars['LINK_GRANTED']) and returns true.
    def grant ctx
        exp = ctx.queries['exp']
        sig = ctx.queries['sig']
        return false unless exp && sig && exp.to_i > Time.now.to_i
        path = (ctx.vars['BASE_PATH'] + ctx.vars['APP_PATH']).join("/")
        return false unless Rack::Utils.secure_compare(sign(path, ctx.queries['o'], exp), sig)
        ctx.vars['LINK_GRANTED'] = true
        ctx.vars['SESSION_HTML'] = ""
        true
    end

    def sign path, op, exp
        OpenSSL::HMAC.hexdigest("SHA256", key, [path, op.to_s, exp].join("\n"))
    end

    def key
        @lock.synchronize { @key ||= load_key }
    end

    def load_key
        path = File.join(WebApp.state_dir, "link.key")
        begin
            File.read(path).strip
        rescue Errno::ENOENT
            FileUtils.mkdir_p WebApp.state_dir, mode: 0700
            key = SecureRandom.hex(32)
            File.open(path, File::WRONLY | File::CREAT | File::EXCL, 0600) { |f| f.puts key }
            key
        end
    end
end

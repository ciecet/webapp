require 'json'
require 'securerandom'
require 'digest'
require 'fileutils'
require_relative 'webapp'

# Devices paired with an account by a code shown on their screen. Mounted
# at <app>/pair, outside Session, it answers the device itself: POST
# {name, width?, height?, format?} starts pairing and answers {token,
# code}; DELETE with the token ends it. Session (devices:) asks it about
# the token on every other device request. The app's pages call manage,
# where a logged-in user allows a waiting device by its code, or revokes
# one of their own. What the fields mean is up to the app.
#
# Paired devices are saved as <name>.devices.json in the state directory.
# Waiting ones, and when each device was last seen, live in memory only:
# one not seen since the start is listed as last seen then, which is
# true of how long it has been unused at least.
class Devices
    CODE_AGE = 10*60                    # a waiting code expires
    WAITING = 20                        # at most this many wait at once
    LETTERS = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789".chars    # no I, O, 0, 1
    FIELDS = %w(name width height format)   # of a pair request

    # formats: what a device may give as its format, none by default;
    # clock (anything with now) is there for the tests
    def initialize name, formats: [], clock: Time
        @file = File.join(WebApp.state_dir, "#{name}.devices.json")
        @formats = formats
        @clock = clock
        @lock = Mutex.new
        @paired = load      # token digest => {id:, user:, name:, width:, ..}
        @waiting = {}       # token digest => {code:, since:, name:, ..}
        @seen = {}          # device id => time of its last request
        @started = clock.now
    end

    def call ctx
        unless ctx.vars['APP_PATH'].empty?
            raise WebApp::NotFound, "no such pair request"
        end
        case ctx.env['REQUEST_METHOD']
        when "POST" then start ctx
        when "DELETE" then finish ctx
        else raise WebApp::NotFound, "#{ctx.env['REQUEST_METHOD']} on pair"
        end
    end

    # For Session: nil when the request carries no device token. Otherwise
    # :granted, with SESSION_USER and SESSION_DEVICE set, or :refused after
    # answering 403 with the code (still waiting) or 401 (unknown token).
    def grant ctx
        token = bearer(ctx) or return nil
        key = digest(token)
        @lock.synchronize {
            expire
            if (device = @paired[key])
                @seen[device[:id]] = @clock.now
                ctx.vars['SESSION_USER'] = device[:user]
                ctx.vars['SESSION_DEVICE'] = device.dup.freeze
                ctx.vars['SESSION_HTML'] = ""
                :granted
            elsif (waiting = @waiting[key])
                reply_json ctx, 403, {code: waiting[:code]}
                :refused
            else
                ctx.log "pair: unknown device token " +
                        "(revoked, unpaired, or its code expired)"
                unauthorized ctx
                :refused
            end
        }
    end

    # Requests of the app's pages, for a logged-in user. GET lists the
    # waiting devices and the user's own; POST allow {code} or revoke {id}
    # changes them, then lists them again.
    def manage ctx, user, op
        case [ctx.env['REQUEST_METHOD'], op]
        in ["GET", []]
        in ["POST", ["allow"]]
            same_site ctx
            allow ctx, json_body(ctx)["code"], user
        in ["POST", ["revoke"]]
            same_site ctx
            revoke ctx, json_body(ctx)["id"], user
        else
            raise WebApp::NotFound, "no such devices request"
        end
        @lock.synchronize {
            expire
            reply_json ctx, 200, listing(user)
        }
    end

    private

    # What the device sent goes to the log, so that a missing or misspelt
    # field shows there
    def start ctx
        body = json_body(ctx)
        info = device_info(body)
        token = SecureRandom.hex(32)
        @lock.synchronize {
            expire
            @waiting.shift while @waiting.size >= WAITING
            code = new_code
            @waiting[digest(token)] = info.merge(code:, since: @clock.now)
            reply_json ctx, 200, {token:, code:}
            ignored = body.keys - FIELDS
            ctx.log "pair: #{code} waits as #{info}" +
                    (ignored.empty? ? "" : ", ignoring #{ignored.join(", ")}") +
                    "; sent #{sent(ctx)}"
        }
    rescue WebApp::BadRequest
        ctx.log "pair: refused; sent #{sent(ctx)}"
        raise
    end

    # The body comes as bytes; the log line is UTF-8
    def sent ctx
        body = ctx.content.to_s.dup.force_encoding("UTF-8").scrub
        body[0, 300].gsub(/\s+/, " ")
    end

    def finish ctx
        token = bearer(ctx)
        key = token && digest(token)
        @lock.synchronize {
            if key && (waiting = @waiting.delete(key))
                ctx.log "pair: #{waiting[:code]} given up by the device"
                ctx.reply 204
            elsif key && (device = @paired.delete(key))
                @seen.delete(device[:id])
                save
                ctx.log "pair: #{describe(device)} of #{device[:user]} " +
                        "unpaired itself"
                ctx.reply 204
            else
                unauthorized ctx
            end
        }
    end

    def allow ctx, code, user
        @lock.synchronize {
            expire
            (key, waiting) = @waiting.find { |_, w| w[:code] == code }
            raise WebApp::NotFound, "no device waits with #{code}" unless key
            @waiting.delete(key)
            device = waiting.slice(:name, :width, :height, :format).
                    merge(id: new_id, user:)
            @paired[key] = device
            @seen[device[:id]] = @clock.now     # it was waiting just now
            save
            ctx.log "pair: #{user} allowed #{code}: #{describe(device)}"
        }
    end

    def revoke ctx, id, user
        @lock.synchronize {
            (key, device) = @paired.find { |_, d|
                d[:id] == id && d[:user] == user
            }
            raise WebApp::NotFound, "#{user} has no device #{id}" unless key
            @paired.delete(key)
            @seen.delete(id)
            save
            ctx.log "pair: #{user} revoked #{describe(device)}"
        }
    end

    def describe device
        "device #{device[:id]} #{device[:name].inspect}"
    end

    def listing user
        mine = @paired.values.select { |d| d[:user] == user }
        {
            waiting: @waiting.values.map { |w|
                w.slice(:code, :name, :width, :height, :format)
            },
            mine: mine.map { |d|
                d.slice(:id, :name, :width, :height, :format).
                        merge(last: (@seen[d[:id]] || @started).to_i)
            },
        }
    end

    # name, width, height and format of a pair request, checked
    def device_info body
        name = body["name"]
        unless name.is_a?(String) && (1..40).cover?(name.length)
            raise WebApp::BadRequest, "name #{name.inspect}"
        end
        info = {name:}
        %w(width height).each { |k|
            v = body[k] or next
            unless v.is_a?(Integer) && (1..999_999_999).cover?(v)
                raise WebApp::BadRequest, "#{k} #{v.inspect}"
            end
            info[k.to_sym] = v
        }
        if (f = body["format"])
            unless @formats.include?(f)
                raise WebApp::BadRequest, "format #{f.inspect}"
            end
            info[:format] = f
        end
        info
    end

    # A page of another site can make the browser post here, login cookie
    # and all. Browsers send Origin with every POST.
    def same_site ctx
        origin = ctx.env['HTTP_ORIGIN'].to_s
        unless origin.sub(%r{\Ahttps?://}, "") == ctx.vars['HOST_ADDR']
            raise WebApp::Forbidden, "POST from #{origin.inspect}"
        end
    end

    def json_body ctx
        body = JSON.parse(ctx.content.to_s)
        raise WebApp::BadRequest, "not a JSON object" unless body.is_a?(Hash)
        body
    rescue JSON::ParserError => e
        raise WebApp::BadRequest, "bad JSON: #{e.message}"
    end

    def bearer ctx
        ctx.env['HTTP_AUTHORIZATION'].to_s[/\ABearer\s+(\S+)\z/, 1]
    end

    # Only digests are kept, so the saved file can't be used as tokens
    def digest token
        Digest::SHA256.hexdigest(token)
    end

    def new_code
        loop {
            code = Array.new(6) { LETTERS.sample(random: SecureRandom) }.join
            return code unless @waiting.any? { |_, w| w[:code] == code }
        }
    end

    def new_id
        loop {
            id = SecureRandom.hex(4)
            return id unless @paired.any? { |_, d| d[:id] == id }
        }
    end

    def expire
        now = @clock.now
        @waiting.delete_if { |_, w| now - w[:since] >= CODE_AGE }
    end

    def reply_json ctx, status, data
        ctx.reply status, "Content-Type: application/json"
        ctx.io.write JSON.generate(data)
    end

    def unauthorized ctx
        ctx.reply 401, "WWW-Authenticate: Bearer"
    end

    def load
        list = JSON.parse(File.read(@file), symbolize_names: true)
        list.to_h { |d| [d.delete(:token_sha256), d] }
    rescue Errno::ENOENT
        {}
    rescue JSON::ParserError, NoMethodError, TypeError => e
        warn "Devices: ignoring #{@file}: #{e.message}"     # as Session does
        {}
    end

    def save
        FileUtils.mkdir_p File.dirname(@file), mode: 0700
        list = @paired.map { |key, d| d.merge(token_sha256: key) }
        tmp = "#{@file}.tmp"
        File.open(tmp, "w", 0600) { |f| f.write JSON.pretty_generate(list) }
        File.rename tmp, @file
    end
end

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
# where a logged-in user sees the waiting devices and their own, allows a
# waiting one, revokes one of their own, or gives either a name of their
# choice in place of the one the device sent, naming each by its id in
# the path. A waiting device's id is the code it shows, and stays its id
# once allowed. What the fields mean is up to the app.
#
# A browser can pair too, to use the app without a login of its own:
# GET <app>/pair is a page that pairs it, shows the code, and goes on to
# the app once allowed. Its token is not given to the page but kept in an
# HttpOnly cookie (<name>_device), which Session passes to grant_cookie
# when the request is not logged in: the answers are those of a token,
# except for the app's own page (its root), which is for people.
#
# Paired devices are saved as <name>.devices.json in the state directory.
# Waiting ones, and when each device was last seen, live in memory only:
# one not seen since the start is listed as last seen then, which is
# true of how long it has been unused at least.
class Devices
    CODE_AGE = 10*60                    # a waiting code expires
    WAITING = 20                        # at most this many wait at once
    LETTERS = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789".chars    # no I, O, 0, 1
    FIELDS = %w(name width height format cookie)    # of a pair request
    COOKIE_AGE = 10*365*24*60*60        # a paired browser stays paired

    # formats: what a device may give as its format, none by default;
    # clock (anything with now) is there for the tests
    def initialize name, formats: [], clock: Time
        @file = File.join(WebApp.state_dir, "#{name}.devices.json")
        @formats = formats
        @cookie = "#{name}_device"
        @clock = clock
        @lock = Mutex.new
        @paired = load      # token digest => {id:, user:, name:, width:, ..}
        @waiting = {}       # token digest => {code:, since:, name:, ..}
        @seen = {}          # device id => time of its last request
        @started = clock.now
    end

    def call ctx
        case [ctx.env['REQUEST_METHOD'], ctx.vars['APP_PATH']]
        in ["GET", []] then page ctx
        in ["POST", []] then start ctx
        in ["DELETE", []] then finish ctx
        else raise WebApp::NotFound, "no such pair request"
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
                admit ctx, device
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

    # For Session, on a request that is not logged in: as grant, for the
    # token in the cookie. An unknown one is cleared with its 401. The
    # app's page instead sends one still waiting to the pairing page, and
    # goes on as without a cookie otherwise: nil, for its login.
    def grant_cookie ctx
        token = ctx.cookies[@cookie] or return nil
        key = digest(token)
        @lock.synchronize {
            expire
            if (device = @paired[key])
                admit ctx, device
                :granted
            elsif ctx.vars['APP_PATH'].empty?
                @waiting[key] or return nil
                ctx.reply 302, "Location: #{pair_path(ctx)}"
                :refused
            elsif (waiting = @waiting[key])
                reply_json ctx, 403, {code: waiting[:code]}
                :refused
            else
                ctx.log "pair: unknown browser cookie " +
                        "(revoked, unpaired, or its code expired)"
                unauthorized ctx, cookie(ctx, "", 0)
                :refused
            end
        }
    end

    # Requests of the app's pages, for a logged-in user, at paths below
    # where the app mounts this: GET lists the waiting devices and the
    # user's own; POST <id>/allow, PUT <id>/name {name} or DELETE <id>
    # changes them, then lists them again.
    def manage ctx, user, path
        case [ctx.env['REQUEST_METHOD'], path]
        in ["GET", []]
        in ["POST", [id, "allow"]]
            same_site ctx
            allow ctx, id, user
        in ["PUT", [id, "name"]]
            same_site ctx
            rename ctx, id, json_body(ctx)["name"], user
        in ["DELETE", [id]]
            same_site ctx
            revoke ctx, id, user
        else
            raise WebApp::NotFound, "no such devices request"
        end
        @lock.synchronize {
            expire
            reply_json ctx, 200, listing(user)
        }
    end

    private

    # The pairing page, or the app itself once this browser is paired
    # A browser still waiting is shown the code it has
    def page ctx
        token = ctx.cookies[@cookie]
        key = token && digest(token)
        (paired, code) = @lock.synchronize {
            expire
            [key && @paired.key?(key), key && @waiting[key]&.fetch(:code)]
        }
        if paired
            ctx.reply 302, "Location: #{app_path(ctx)}/"
            return
        end
        ctx.reply 200, "Content-Type: text/html; charset=utf-8"
        ctx.io.write page_html(app_path(ctx), code)
    end

    # What the device sent goes to the log, so that a missing or misspelt
    # field shows there. With "cookie": true (the pairing page) the token
    # goes into the browser's cookie instead of the answer.
    def start ctx
        body = json_body(ctx)
        info = device_info(body)
        browser = body["cookie"] == true
        same_site ctx if browser
        token = SecureRandom.hex(32)
        @lock.synchronize {
            expire
            @waiting.shift while @waiting.size >= WAITING
            code = new_code
            @waiting[digest(token)] = info.merge(code:, since: @clock.now)
            if browser
                ctx.reply 200, "Content-Type: application/json",
                        cookie(ctx, token, COOKIE_AGE)
                ctx.io.write JSON.generate({code:})
            else
                reply_json ctx, 200, {token:, code:}
            end
            ignored = body.keys - FIELDS
            ctx.log "pair: #{code} waits as #{info}" +
                    (browser ? " (a browser)" : "") +
                    (ignored.empty? ? "" : ", ignoring #{ignored.join(", ")}") +
                    "; sent #{sent(ctx)}"
        }
    rescue WebApp::BadRequest, WebApp::Forbidden
        ctx.log "pair: refused; sent #{sent(ctx)}"
        raise
    end

    # The body comes as bytes; the log line is UTF-8
    def sent ctx
        body = ctx.content.to_s.dup.force_encoding("UTF-8").scrub
        body[0, 300].gsub(/\s+/, " ")
    end

    # A device sends its token; a paired browser has it in the cookie,
    # which is cleared either way
    def finish ctx
        token = bearer(ctx) || ctx.cookies[@cookie]
        key = token && digest(token)
        clear = ctx.cookies[@cookie] ? [cookie(ctx, "", 0)] : []
        @lock.synchronize {
            if key && (waiting = @waiting.delete(key))
                ctx.log "pair: #{waiting[:code]} given up by the device"
                ctx.reply 204, *clear
            elsif key && (device = @paired.delete(key))
                @seen.delete(device[:id])
                save
                ctx.log "pair: #{describe(device)} of #{device[:user]} " +
                        "unpaired itself"
                ctx.reply 204, *clear
            else
                unauthorized ctx
            end
        }
    end

    # From the app's requests, where this is mounted
    def pair_path ctx
        ctx.vars['BASE_PATH'].map { |s| "/#{s}" }.join + "/pair"
    end

    # The app's path, e.g. "/app" for this at "/app/pair"
    def app_path ctx
        ctx.vars['BASE_PATH'][0..-2].map { |s| "/#{s}" }.join
    end

    # Only the app gets it, only from this site, and scripts can't read it
    def cookie ctx, value, age
        path = app_path(ctx)
        secure = Rack::Request.new(ctx.env).ssl? ? "; Secure" : ""
        "Set-Cookie: #{@cookie}=#{value}; Path=#{path.empty? ? "/" : path}; " +
                "Max-Age=#{age}; HttpOnly; SameSite=Strict#{secure}"
    end

    # The request is now the device's, acting for the user who allowed it
    def admit ctx, device
        @seen[device[:id]] = @clock.now
        ctx.vars['SESSION_USER'] = device[:user]
        ctx.vars['SESSION_DEVICE'] = device.dup.freeze
        ctx.vars['SESSION_HTML'] = ""
    end

    def allow ctx, code, user
        @lock.synchronize {
            expire
            (key, waiting) = @waiting.find { |_, w| w[:code] == code }
            raise WebApp::NotFound, "no device waits with #{code}" unless key
            @waiting.delete(key)
            device = waiting.slice(:name, :width, :height, :format).
                    merge(id: code, user:)
            @paired[key] = device
            @seen[device[:id]] = @clock.now     # it was waiting just now
            save
            ctx.log "pair: #{user} allowed #{code}: #{describe(device)}"
        }
    end

    # A waiting device, whose name stays once allowed, or one of the
    # user's own
    def rename ctx, id, name, user
        name = checked_name(name)
        @lock.synchronize {
            expire
            if (waiting = @waiting.values.find { |w| w[:code] == id })
                ctx.log "pair: #{user} renamed #{id} " +
                        "#{waiting[:name].inspect} to #{name.inspect}"
                waiting[:name] = name
            else
                device = @paired.values.find { |d|
                    d[:id] == id && d[:user] == user
                } or raise WebApp::NotFound, "#{user} has no device #{id}"
                ctx.log "pair: #{user} renamed #{describe(device)} " +
                        "to #{name.inspect}"
                device[:name] = name
                save
            end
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
                {id: w[:code]}.merge(w.slice(:name, :width, :height, :format))
            },
            mine: mine.map { |d|
                d.slice(:id, :name, :width, :height, :format).
                        merge(last: (@seen[d[:id]] || @started).to_i)
            },
        }
    end

    # name, width, height and format of a pair request, checked
    def device_info body
        info = {name: checked_name(body["name"])}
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

    # As a device sends it, or a user gives it
    def checked_name name
        unless name.is_a?(String) && (1..40).cover?(name.length)
            raise WebApp::BadRequest, "name #{name.inspect}"
        end
        name
    end

    # A page of another site can make the browser post here, login cookie
    # and all. Browsers send Origin with every request but GET and HEAD.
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

    # Not the code of another waiting device, nor the id of a paired one,
    # since it becomes this device's id once allowed
    def new_code
        loop {
            code = Array.new(6) { LETTERS.sample(random: SecureRandom) }.join
            next if @waiting.any? { |_, w| w[:code] == code }
            return code unless @paired.any? { |_, d| d[:id] == code }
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

    def unauthorized ctx, *headers
        ctx.reply 401, "WWW-Authenticate: Bearer", *headers
    end

    # Shows the code until a logged-in user allows it, then opens the app.
    # It asks for itself again: page answers a redirect to the app once
    # paired, and a page without the code once the code is gone. Giving up
    # leads to the app, for its login. No backslashes in the heredoc: Ruby
    # would take them.
    def page_html app, code
        <<~HTML
        <!DOCTYPE html>
        <html lang="ko"><head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>pair</title>
        <style>
        body { margin: 0; height: 100vh; display: flex; align-items: center;
                justify-content: center; text-align: center;
                background: #000; color: #eee; font: 16px sans-serif; }
        #code { font-size: 64px; letter-spacing: 8px; margin: 20px 0; }
        button { font-size: 16px; }
        </style>
        </head><body><div>
        <div>이 브라우저를 기기로 쓰려면, 로그인한 다른 브라우저에서
          #{app}/ 를 열고 이 코드를 허용하세요</div>
        <div id="code">&hellip;</div>
        <button onclick="giveUp()">그만두기</button>
        </div>
        <script>
        const app = #{JSON.generate(app)};
        let code = #{JSON.generate(code)};     // null: none yet

        function name ()
        {
            const p = navigator.userAgentData?.platform || navigator.platform;
            return ("브라우저 " + (p || "")).trim().slice(0, 40);
        }

        async function start ()
        {
            const res = await fetch(app + "/pair", {
                method: "POST",
                headers: {"Content-Type": "application/json"},
                body: JSON.stringify({name: name(), cookie: true}),
            });
            if (!res.ok) throw new Error("pair: " + res.status);
            return (await res.json()).code;
        }

        async function check ()
        {
            let delay = 5000;
            try {
                if (!code) code = await start();
                document.getElementById("code").textContent = code;
                const res = await fetch(app + "/pair");
                if (res.redirected) {
                    location.replace(app + "/");
                    return;
                }
                const page = res.ok ? await res.text() : null;
                if (page !== null && !page.includes(JSON.stringify(code))) {
                    code = null;
                    delay = 0;
                }
            } catch (e) {
                console.error(e);
            }
            setTimeout(check, delay);
        }

        async function giveUp ()
        {
            await fetch(app + "/pair", {method: "DELETE"});
            location.replace(app + "/");
        }

        check();
        </script>
        </body></html>
        HTML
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

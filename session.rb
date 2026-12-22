#require 'openid'
#require 'openid/extensions/ax'
#require 'openid/store/filesystem'
#require 'digest/sha1'
require 'securerandom'
require 'erb'
require 'json'
require 'fileutils'
require 'signet/oauth_2/client'
require_relative 'webapp'
require_relative 'signedlink'

class Session

    DEFAULT_TIMEOUT = 7*24*60*60
    # Sessions survive restarts in a private state directory.
    DBFILE = File.join(WebApp.state_dir, "sessions.json")

    @@lock = Mutex.new
    @@sessions = begin
        JSON.parse(File.read(DBFILE)).transform_values { |s|
            s = s.transform_keys(&:to_sym)
            s[:state] = s[:state].to_sym
            s
        }
    rescue Errno::ENOENT
        {}
    rescue JSON::ParserError, NoMethodError => e
        warn "Session: ignoring #{DBFILE}: #{e.message}"
        {}
    end

    # Without app, this is where Google returns every login, whichever page
    # started it: at the redirect URI. It only passes the login on to that
    # page, whose own Session completes it. devices (Devices) lets paired
    # devices in by their token.
    def initialize app = nil, users: nil, devices: nil, timeout: DEFAULT_TIMEOUT
        @app = app
        @users = users
        @devices = devices
        @timeout = timeout
    end

    # Credentials come from the environment (see README, SECRETS)
    def Session.createClient
        Signet::OAuth2::Client.new(
                :client_id => ENV['GOOGLE_CLIENT_ID'],
                :client_secret => ENV['GOOGLE_CLIENT_SECRET'],
                :scope => 'openid email profile',
                :authorization_uri => 'https://accounts.google.com/o/oauth2/auth',
                :token_credential_uri =>  'https://www.googleapis.com/oauth2/v4/token',
                :redirect_uri => ENV.fetch('GOOGLE_REDIRECT_URI', 'https://ciecet.net/oauth'))
    end

    # What Google gets with a login and returns unchanged: a token that only
    # this browser's session knows, and the page to go back to
    def login_state ctx
        path = (ctx.vars['BASE_PATH'] + ctx.vars['APP_PATH']).
                map { |name| ERB::Util.url_encode(name) }.join("/")
        "token=#{SecureRandom.hex(16)}&url=/#{path}"
    end

    # The page a returned login goes back to. Anyone can make up a state, so
    # it is always one of this host.
    def login_page ctx
        path = ctx.queries['state'].to_s[%r{\Atoken=\h+&url=(/[!-~]*)\z}, 1] or
                raise WebApp::NotFound, "no login comes back with this"
        "https://#{ctx.vars['HOST_ADDR']}#{path}"
    end

    # The cookie is for the paths of this instance only, as others on the
    # same host name have their own logins (BASE_PATH, see README). Of two
    # with the same name, a browser sends the one of the longer path first,
    # and the first is the one read.
    def cookie_path
        base = ENV['BASE_PATH'].to_s
        base.empty? ? "/" : base
    end

    # Starts a session, for each visit without a cookie of one, and returns
    # its id. Bots start many, so this is where old ones are dropped.
    def start state
        sid = SecureRandom.hex(20)
        @@lock.synchronize {
            drop_old
            @@sessions[sid] = {:state => state, :ctime => Time.now.to_i}
        }
        sid
    end

    # Those older than the timeout; under the lock
    def drop_old
        now = Time.now.to_i
        @@sessions.delete_if { |_, s| now - (s[:stime] || s[:ctime] || 0) > @timeout }
    end

    # Writes all sessions, dropping the old ones.
    def save
        @@lock.synchronize {
            drop_old
            FileUtils.mkdir_p File.dirname(DBFILE), mode: 0700
            tmp = "#{DBFILE}.tmp"
            File.open(tmp, "w", 0600) { |f| f.write JSON.generate(@@sessions) }
            File.rename tmp, DBFILE
        }
    end

    # A login is for all paths; whether its account may come in is each
    # Session's own, on every request
    def allowed? session
        !@users || @users.include?(session[:user])
    end

    def call ctx
        unless @app
            ctx.reply 302,
                    "Location: #{login_page(ctx)}?#{ctx.env['QUERY_STRING']}"
            return
        end

        burl = %(https://#{ctx.vars['HOST_ADDR']}/#{
            ctx.vars['BASE_PATH'].join("/").to_http})
        curl = %(https://#{ctx.vars['HOST_ADDR']}/#{
            (ctx.vars['BASE_PATH'] + ctx.vars['APP_PATH']).join("/").to_http})

        # a device's token goes before anything else (see devices.rb)
        case @devices&.grant(ctx)
        when :granted then return @app.call(ctx)
        when :refused then return
        end

        # a signed link opens its one path without login (see signedlink.rb)
        return @app.call(ctx) if SignedLink.grant(ctx)

        sid = ctx.cookies['sid']
        session = @@sessions[sid]

        # a browser's device cookie, answered as a token, unless its user is
        # logged in, or logging in or out: the Google login goes first (see
        # devices.rb)
        state = session && session[:state]
        logged_in = state == :authenticated &&
                Time.now.to_i - session[:stime] < @timeout && allowed?(session)
        if @devices && !ctx.queries["o"] && state != :trylogin && !logged_in
            case @devices.grant_cookie(ctx)
            when :granted
                ctx.vars['SESSION_HTML'] =
                        %([<a href="?o=login">login by google-id</a>])
                return @app.call(ctx)
            when :refused then return
            end
        end

        # ensure session data
        unless sid && session
            # the redirect drops ?o=login: the state keeps it
            sid = start(ctx.queries["o"] == "login" ? :trylogin : :anonymous)
            secure = Rack::Request.new(ctx.env).ssl? ? "; Secure" : ""
            ctx.reply 302,
                "Set-Cookie: sid=#{sid}; Path=#{cookie_path}; Max-Age=#{@timeout}; HttpOnly; SameSite=Lax#{secure}",
                %(Location: #{curl})
            return
        end

        case session[:state]
        when :anonymous
            # with devices, the app offers pairing besides the login
            if (@users && !@devices) || ctx.queries["o"] == "login"
                session[:state] = :trylogin
                ctx.reply 302, %(Location: #{curl})
            else
                ctx.vars['SESSION_HTML'] = %([<a href="?o=login">login by google-id</a>])
                @app.call ctx
            end
        when :authenticated
            if (Time.now.to_i - session[:stime]) < @timeout
                if ctx.queries["o"] == "logout"
                    # then as anonymous, above
                    session[:state] = :anonymous
                    save
                    ctx.reply 302, %(Location: #{curl})
                elsif !allowed?(session)
                    # with the way out, to log in as another account
                    ctx.log "403 #{session[:user]} is not allowed here"
                    ctx.reply 403, "Content-Type: text/html; charset=utf-8"
                    ctx.io.write %(<!DOCTYPE html><html><body>#{
                        session[:user].to_s.to_html} is not allowed here. [<a
                        href="?o=logout">logout</a>]</body></html>)
                else
                    ctx.vars['SESSION_USER'] = session[:user]
                    ctx.vars['SESSION_HTML'] = %([<a href="?o=logout">logout</a>])
                    @app.call ctx
                end
            else
                session[:state] = :trylogin
                ctx.reply 302, %(Location: #{curl})
            end
        when :trylogin

            unless ctx.queries['code']
                # => "https://example.org/oauth/authorization?response_type=code&client_id=client_id&redirect_uri=http://localhost:8080/oauth2/callback"
                # google's example
                #https://accounts.google.com/o/oauth2/v2/auth?
                #client_id=424911365001.apps.googleusercontent.com&
                #response_type=code&
                #scope=openid%20email&
                #redirect_uri=https://oauth2-login-demo.example.com/code&
                #state=security_token%3D138r5719ru3e1%26url%3Dhttps://oauth2-login-demo.example.com/myHome&
                #login_hint=jsmith@example.com&
                #openid.realm=example.com&
                #hd=example.com

                # => OAuth2::Response
                # google example
                # https://oa2cb.example.com/code?
                # state=security_token%3D138r5719ru3e1%26url%3Dhttps://oa2cb.example.com/myHome&
                # code=4/P7q7W91a-oMsCeLvIaQm6bTrgtp7

                session[:oauth_state] = login_state(ctx)
                auth_uri = Session.createClient.authorization_uri(state: session[:oauth_state])
                ctx.reply 302, %(Location: #{auth_uri})
                return
            end

            # the callback must carry the state we sent (login CSRF)
            expected = session.delete(:oauth_state)
            got = ctx.queries['state']
            unless expected && got && Rack::Utils.secure_compare(expected, got)
                raise WebApp::Forbidden, "OAuth state mismatch"
            end

            client = Session::createClient
            client.code = ctx.queries['code']
            client.fetch_access_token!

            # Token request
            #POST /oauth2/v4/token HTTP/1.1
            #Host: www.googleapis.com
            #Content-Type: application/x-www-form-urlencoded
            #
            #code=4/P7q7W91a-oMsCeLvIaQm6bTrgtp7&
            #client_id=8819981768.apps.googleusercontent.com&
            #client_secret={client_secret}&
            #redirect_uri=https://oauth2-login-demo.example.com/code&
            #grant_type=authorization_code

            # Token response
            #access_token    A token that can be sent to a Google API.
            #id_token    A JWT that contains identity information about the user that is digitally signed by Google.
            #expires_in  The remaining lifetime of the access token.
            #token_type  Identifies the type of token returned. At this time, this field always has the value Bearer.
            #refresh_token (optional)    This field is only present if access_type=offline is included in the authentication request. For details, see Refresh tokens.

=begin
decoded_id_token
{"iss"=>"https://accounts.google.com", "at_hash"=>"HK6E_P6Dh8Y93mRNtsDB1Q", "aud"=>"1234987819200.apps.googleusercontent.com", "sub"=>"10769150350006150715113082367", "email_verified"=>true, "azp"=>"1234987819200.apps.googleusercontent.com", "email"=>"jsmith@example.com", "iat"=>1353601026, "exp"=>1353604926, "name"=>"J Smith", "picture"=>"https://example.com/photo.jpg", "given_name"=>"J", "family_name"=>"Smith", "locale"=>"en"}
=end
            token = client.decoded_id_token
            email = token["email"]
            # who it is only: its access is checked on each request (allowed?)
            unless token["email_verified"]
                session.replace :state => :anonymous
                raise WebApp::Forbidden,
                        "Authentication failed: #{email} is not verified"
            end

            session[:stime] = Time.now.to_i
            session[:user] = email
            session[:state] = :authenticated
            save
            ctx.reply 302, %(Location: #{login_page(ctx)})
            return
        else
            raise "Invalid session state."
        end
    end
end


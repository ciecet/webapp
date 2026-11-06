#require 'openid'
#require 'openid/extensions/ax'
#require 'openid/store/filesystem'
#require 'digest/sha1'
require 'signet/oauth_2/client'

class Session

    DEFAULT_TIMEOUT = 7*24*60*60
    DBFILE="/tmp/session.cache"

    @@sessions = {}
    if File.file?(DBFILE)
        @@sessions = eval(File.read(DBFILE))
    end

    def initialize app, users=nil, timeout=DEFAULT_TIMEOUT
        @app = app
        @users = users
        @timeout = timeout
    end

    # Credentials come from the environment (see README, SECRETS).
    def Session.createClient
        Signet::OAuth2::Client.new(
                :client_id => ENV['GOOGLE_CLIENT_ID'],
                :client_secret => ENV['GOOGLE_CLIENT_SECRET'],
                :scope => 'openid email profile',
                :authorization_uri => 'https://accounts.google.com/o/oauth2/auth',
                :token_credential_uri =>  'https://www.googleapis.com/oauth2/v4/token',
                :redirect_uri => 'https://ciecet.net/media')
    end
    @@auth_uri = createClient.authorization_uri

    def save
        open(DBFILE, "w") { |f|
            f.puts @@sessions.inspect
        }
    end

    def call ctx
        burl = %(https://#{ctx.vars['HOST_ADDR']}/#{
            ctx.vars['BASE_PATH'].join("/").to_http})
        curl = %(https://#{ctx.vars['HOST_ADDR']}/#{
            (ctx.vars['BASE_PATH'] + ctx.vars['APP_PATH']).join("/").to_http})

        sid = ctx.queries['sid'] || ctx.cookies['sid']
        session = @@sessions[sid]

        # ensure session data
        unless sid && session
            sha1 = Digest::SHA1.new
            sha1 << ctx.env['REMOTE_ADDR']
            sha1 << ctx.env['REMOTE_PORT']
            sha1 << rand.to_s
            sid = sha1.hexdigest
            @@sessions[sid] = {:state => :anonymous}
            ctx.reply 302,
                "Set-Cookie: sid=#{sid}; Path=/; Max-Age=#{@timeout}; HttpOnly",
                %(Location: #{curl})
            return
        end

        case session[:state]
        when :anonymous
            if @users || ctx.queries["o"] == "login"
                session[:state] = :trylogin
                ctx.reply 302, %(Location: #{curl})
            else
                ctx.vars['SESSION_HTML'] = %([<a href="?o=login">login by google-id</a>])
                @app.call ctx
            end
        when :authenticated
            if (Time.now.to_i - session[:stime]) < @timeout
                if ctx.queries["o"] == "logout"
                    session[:state] = @users ? :trylogin : :anonymous
                    save
                    ctx.reply 302, %(Location: #{curl})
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

                session[:url] = curl
                ctx.reply 302, %(Location: #{@@auth_uri})
                return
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
            email = client.decoded_id_token["email"]
            unless (!@users || @users.include?(email))
                session.replace :state => :anonymous
                throw "Authentication failed: #{r.message}"
            end

            session[:stime] = Time.now.to_i
            session[:user] = email
            session[:state] = :authenticated
            url = session.delete(:url)
            save
            ctx.reply 302, %(Location: #{url})
            return
        else
            throw "Invalid session state."
        end
    end
end


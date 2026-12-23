# The application map used by the golden tests.
#
# Same building blocks as etc/site.rb, pointed at the fixture tree. Google login
# can't run locally, so /media and /album sit behind FakeSession, which
# takes the user from a "testuser" cookie. /doc keeps the real Session to
# cover its redirect flow up to the Google hand-off.
require_relative '../webapp'
require_relative '../session'
require_relative '../mediabrowser'
require_relative '../album'
require_relative '../devices'
require_relative '../foldertree'
require_relative 'fixtures'

module TestApp
    class FakeSession
        def initialize app, devices: nil
            @app = app
            @devices = devices
        end

        # device tokens and signed links as Session does
        def call ctx
            case @devices&.grant(ctx)
            when :granted then return @app.call(ctx)
            when :refused then return
            end
            return @app.call(ctx) if SignedLink.grant(ctx)
            user = ctx.cookies["testuser"]
            ctx.vars['SESSION_USER'] = user
            ctx.vars['SESSION_HTML'] = user ? "[#{user}]" : ""
            @app.call ctx
        end
    end

    # Shows what the app sees of the request.
    class Echo
        def call ctx
            ctx.reply 200, "Content-Type: text/plain"
            ctx.io.write "method=#{ctx.env['REQUEST_METHOD']}\n"
            ctx.io.write "content=#{ctx.content.inspect}\n"
            ctx.io.write "queries=#{ctx.queries.inspect}\n"
            ctx.io.write "cookies=#{ctx.cookies.inspect}\n"
            ctx.io.write "app_path=#{ctx.vars['APP_PATH'].inspect}\n"
            ctx.io.write "base_path=#{ctx.vars['BASE_PATH'].inspect}\n"
            ctx.io.write "host_addr=#{ctx.vars['HOST_ADDR']}\n"
        end
    end

    module_function

    def build media
        users = [Fixtures::ADMIN, Fixtures::GUEST]

        # The clock stands still, so the sequence stays at number 1 during
        # a run.
        clock = Struct.new(:now).new(0)
        devices = Devices.new("album", formats: ImageConverter::FORMATS)
        tree = FolderTree.new(media)
        album = Album.new(tree.below("album"), [Fixtures::ADMIN],
                devices:, clock:, random: Random.new(1))

        WebApp::AppMap.new \
            "/media" => FakeSession.new(MediaBrowser.new(tree, [Fixtures::ADMIN])),
            "/files" => WebApp::Dir.new(media),
            "/doc" => Session.new(WebApp::Dir.new(File.join(media, "sub")), users:),
            "/album/pair" => devices,       # before "/album", as in etc/site.rb
            "/album" => FakeSession.new(album, devices:),
            "/echo" => Echo.new,
            "/dump" => WebApp::Dump.new,
            "/cgi" => WebApp::CGI.new(File.join(__dir__, "hello.cgi"))
    end
end

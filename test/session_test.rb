#!/usr/bin/env ruby
# Session with a session put in place by hand: the Google login itself
# can't run here.
#
#   tools/test ruby test/session_test.rb
require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require 'rack'
require 'uri'

# Session reads its state directory when loaded
STATE = Dir.mktmpdir("session-test-")
ENV['WEBAPP_STATE_DIR'] = STATE
ENV['GOOGLE_CLIENT_ID'] = "client"
Minitest.after_run { FileUtils.rm_rf STATE }
require_relative '../session'

class SessionTest < Minitest::Test
    USER = "a@example.com"

    # A request with a session logged in as user, and who the app saw
    def as user, users:, query: ""
        sid = SecureRandom.hex(20)
        now = Time.now.to_i
        sessions[sid] = {state: :authenticated, user:, stime: now}
        seen = nil
        app = ->(ctx) { seen = ctx.vars['SESSION_USER']; ctx.reply 200 }
        res = Rack::MockRequest.new(WebApp::RackApp.new(
                Session.new(app, users:))).get("/#{query}",
                "HTTP_COOKIE" => "sid=#{sid}")
        @body = res.body
        [res.status, seen]
    end

    def test_a_listed_account_gets_in
        assert_equal [200, USER], as(USER, users: [USER])
    end

    # Logged in where there is no list, or a different one
    def test_an_account_not_listed_is_refused
        assert_equal [403, nil], as("b@example.com", users: [USER])
        assert_includes @body, 'href="?o=logout"'
    end

    # Google's part of a login, which takes the code and knows who it is
    ACCOUNTS = {"good" => USER, "other" => "b@example.com"}
    GOOGLE = Struct.new(:code) do
        def fetch_access_token! = ACCOUNTS.fetch(code)
        def decoded_id_token =
            {"email" => ACCOUNTS[code], "email_verified" => true}
    end

    def with_google
        real = Session.method(:createClient)
        Session.define_singleton_method(:createClient) { GOOGLE.new }
        yield
    ensure
        Session.define_singleton_method(:createClient, real)
    end

    # An app for one account, another for anyone, logged in or not, and what
    # Google returns to, as etc/site.rb has them
    def site
        page = ->(ctx) { ctx.reply 200; ctx.io.write ctx.vars['SESSION_USER'] }
        Rack::MockRequest.new(WebApp::RackApp.new(WebApp::AppMap.new(
                "/oauth" => Session.new,
                "/open" => Session.new(page),
                "/app" => Session.new(page, users: [USER]))))
    end

    def follow site, cookie, location
        site.get(location.delete_prefix("https://a.test"),
                "HTTP_HOST" => "a.test", "HTTP_COOKIE" => cookie)
    end

    # Starts a login at a page, in a new browser unless its cookie is given:
    # the cookie, and Google's address
    def start page, cookie = nil
        res = follow(site, cookie, page)
        [res["set-cookie"][/sid=\h+/], URI(res["location"])]
    end

    # The login that went to google comes back, as the account of code
    def finish cookie, google, code
        state = Rack::Utils.parse_query(google.query)["state"]
        with_google {
            follow(site, cookie, "#{state[/url=(.*)/, 1]}?" +
                    Rack::Utils.build_query(state:, code:))
        }
    end

    # Who the browser is logged in as: "" for no one
    def user cookie
        follow(site, cookie, "/open").body
    end

    def test_a_login_comes_back_to_the_page_that_started_it
        page = "/app/%EC%97%AC%ED%96%89%20%26/b"
        (cookie, google) = start(page)
        asked = Rack::Utils.parse_query(google.query)
        assert_equal "accounts.google.com", google.host
        assert_equal "https://ciecet.net/oauth", asked["redirect_uri"]

        back = "/oauth?" + Rack::Utils.build_query(
                state: asked["state"], code: "good", scope: "email")
        res = follow(site, nil, back)
        assert_equal 302, res.status
        assert_nil res["set-cookie"]
        assert_equal "https://a.test#{page}?#{URI(back).query}", res["location"]

        with_google {
            res = follow(site, cookie, res["location"])
            assert_equal [302, "https://a.test#{page}"],
                    [res.status, res["location"]]
        }
        res = follow(site, cookie, res["location"])
        assert_equal [200, USER], [res.status, res.body]
    end

    def test_a_login_another_browser_started_is_refused
        (_, google) = start("/app")
        (other, _) = start("/app")
        assert_equal 403, finish(other, google, "good").status
        assert_equal 403, finish(nil, google, "good").status
        assert_equal "", user(other)
    end

    # Other tabs of the browser ask for more pages while Google asks who it
    # is; an album page does so on its own
    def test_a_login_under_way_changes_nothing_for_other_requests
        (cookie, google) = start("/open?o=login")
        assert_equal "accounts.google.com", google.host
        2.times {
            res = follow(site, cookie, "/open/current")
            assert_equal [200, ""], [res.status, res.body]
        }
        assert_equal 302, finish(cookie, google, "good").status
        assert_equal USER, user(cookie)
    end

    def test_of_two_logins_at_once_both_work_and_the_later_stays
        (cookie, first) = start("/open?o=login")
        (_, second) = start("/open?o=login", cookie)
        assert_equal 302, finish(cookie, second, "good").status
        assert_equal USER, user(cookie)
        assert_equal 302, finish(cookie, first, "other").status
        assert_equal "b@example.com", user(cookie)
    end

    def test_a_login_that_fails_changes_nothing
        (cookie, first) = start("/open?o=login")
        (_, second) = start("/open?o=login", cookie)
        finish cookie, first, "good"
        assert_equal 500, finish(cookie, second, "unknown").status
        assert_equal USER, user(cookie)
    end

    def test_a_login_comes_back_only_once_and_within_an_hour
        (cookie, google) = start("/open?o=login")
        assert_equal 302, finish(cookie, google, "good").status
        assert_equal 403, finish(cookie, google, "good").status

        (cookie, google) = start("/open?o=login")
        states = sessions.fetch(cookie.delete_prefix("sid="))[:oauth_states]
        states.transform_values! { |started| started - 60*60 }
        assert_equal 403, finish(cookie, google, "good").status
        assert_equal "", user(cookie)
    end

    def test_a_returned_login_goes_to_no_other_host
        location = ->(url) {
            query = Rack::Utils.build_query(state: "token=0a&url=#{url}")
            follow(site, nil, "/oauth?#{query}")["location"]
        }
        ["https://b.test/", ".b.test/", "@b.test/", "", "/\r\nX: y", "/a b"].
                each { |url| assert_nil location.(url), url.inspect }
        ["//b.test/", "/\\b.test"].each { |url|
            assert_equal "a.test", location.(url)[%r{\Ahttps://([^/]*)/}, 1]
        }
        assert_equal 404, follow(site, nil, "/oauth").status
        assert_equal 404, follow(site, nil, "/oauth?state=0a1b&code=x").status
    end

    def sessions = Session.class_variable_get(:@@sessions)

    # Most visitors, bots among them, never log in
    def test_a_visit_without_a_login_leaves_nothing
        before = sessions.keys
        res = follow(site, nil, "/open")
        assert_equal [200, nil], [res.status, res["set-cookie"]]
        assert_equal before, sessions.keys
    end

    def test_a_login_starting_drops_the_sessions_of_no_more_use
        now = Time.now.to_i
        in_since = ->(age) { {state: :authenticated, stime: now - age} }
        started = ->(age) {
            {state: :anonymous, oauth_states: {"x" => now - age}}
        }
        sessions.clear
        sessions.update "in" => in_since.(99), "expired" => in_since.(101),
                "under way" => started.(3599), "given up" => started.(3600),
                "out" => {state: :anonymous, stime: now}
        app = WebApp::RackApp.new(Session.new(->(ctx) {}, timeout: 100))
        Rack::MockRequest.new(app).get("/?o=login")
        assert_equal ["in", "under way"], sessions.keys[0..-2]
    end

    # The cookie lasts as long as the login, whenever its session began
    def test_a_finished_login_renews_the_cookie
        (cookie, google) = start("/open?o=login")
        assert_match(/\A#{cookie}; .*Max-Age=#{Session::DEFAULT_TIMEOUT};/,
                finish(cookie, google, "good")["set-cookie"])
    end

    def test_a_login_survives_its_session_being_dropped_meanwhile
        (cookie, google) = start("/open?o=login")
        real = GOOGLE.instance_method(:fetch_access_token!)
        test = self
        GOOGLE.define_method(:fetch_access_token!) { test.sessions.clear }
        assert_equal 302, finish(cookie, google, "good").status
        assert_equal USER, user(cookie)
    ensure
        GOOGLE.define_method(:fetch_access_token!, real)
    end

    # Two instances on one host name, at / and /dev
    def test_an_instance_below_a_path_has_its_own_cookie
        app = WebApp::RackApp.new(Session.new(->(ctx) { ctx.reply 200 }))
        cookie = -> {
            Rack::MockRequest.new(app).get("/?o=login")["set-cookie"]
        }
        assert_includes cookie.(), "; Path=/;"
        ENV['BASE_PATH'] = "/dev"
        assert_includes cookie.(), "; Path=/dev;"
        sid = cookie.()[/sid=(\h+)/, 1]
        res = Rack::MockRequest.new(app).
                get("/", "HTTP_COOKIE" => "sid=#{sid}; sid=other")
        assert_equal 200, res.status
        assert_nil res["set-cookie"]
    ensure
        ENV.delete 'BASE_PATH'
    end

    def test_without_a_list_any_account_gets_in
        assert_equal [200, "b@example.com"], as("b@example.com", users: nil)
    end

    def test_an_account_not_listed_can_still_log_out
        assert_equal [302, nil],
                as("b@example.com", users: [USER], query: "?o=logout")
    end
end

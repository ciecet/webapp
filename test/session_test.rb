#!/usr/bin/env ruby
# Session with a session put in place by hand: the Google login itself
# can't run here.
#
#   tools/test ruby test/session_test.rb
require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require 'rack'

# Session reads its state directory when loaded
STATE = Dir.mktmpdir("session-test-")
ENV['WEBAPP_STATE_DIR'] = STATE
Minitest.after_run { FileUtils.rm_rf STATE }
require_relative '../session'

class SessionTest < Minitest::Test
    USER = "a@example.com"

    # A request with a session logged in as user, and who the app saw
    def as user, users:, query: ""
        sid = SecureRandom.hex(20)
        now = Time.now.to_i
        Session.class_variable_get(:@@sessions)[sid] =
                {state: :authenticated, user:, stime: now, ctime: now}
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

    def test_a_visit_drops_the_sessions_past_the_timeout
        sessions = Session.class_variable_get(:@@sessions)
        now = Time.now.to_i
        sessions["old"] = {state: :anonymous, ctime: now - 101}
        sessions["new"] = {state: :anonymous, ctime: now - 99}
        app = WebApp::RackApp.new(Session.new(->(ctx) {}, timeout: 100))
        sid = Rack::MockRequest.new(app).get("/")["set-cookie"][/sid=(\h+)/, 1]
        refute_includes sessions, "old"
        assert_includes sessions, "new"
        assert_equal :anonymous, sessions[sid][:state]
    end

    def test_without_a_list_any_account_gets_in
        assert_equal [200, "b@example.com"], as("b@example.com", users: nil)
    end

    def test_an_account_not_listed_can_still_log_out
        assert_equal [302, nil],
                as("b@example.com", users: [USER], query: "?o=logout")
    end
end

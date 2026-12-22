#!/usr/bin/env ruby
# Devices: pairing, the token checks Session makes with it, and the
# requests of the app's pages; on a clock the tests move by hand.
#
#   tools/test ruby test/devices_test.rb
require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require 'json'
require 'rack'

# Session reads its state directory when loaded
STATE = Dir.mktmpdir("devices-test-")
ENV['WEBAPP_STATE_DIR'] = STATE
Minitest.after_run { FileUtils.rm_rf STATE }
require_relative '../devices'
require_relative '../session'

class DevicesTest < Minitest::Test
    Clock = Struct.new(:now)
    USER = "a@example.com"
    FILE = File.join(STATE, "test.devices.json")

    def setup
        FileUtils.rm_f FILE
        @clock = Clock.new(Time.at(1_000_000))
        @devices = Devices.new("test", formats: %w(jpeg png), clock: @clock)
    end

    def request app, method, path, body: nil, token: nil, origin: nil,
            cookie: nil
        env = {method: method, input: body && JSON.generate(body)}
        env["CONTENT_TYPE"] = "application/json" if body
        env["HTTP_AUTHORIZATION"] = "Bearer #{token}" if token
        env["HTTP_ORIGIN"] = origin if origin
        env["HTTP_COOKIE"] = cookie if cookie
        env["HTTP_HOST"] = "ciecet.net"
        Rack::MockRequest.new(WebApp::RackApp.new(app)).request(method,
                path, env)
    end

    def pair body = {"name" => "frame"}
        request(@devices, "POST", "/", body:)
    end

    def unpair token
        request(@devices, "DELETE", "/", token:)
    end

    # What the app behind Session sees of a device's request
    def as_device token
        seen = nil
        probe = ->(ctx) {
            seen = ctx.vars.slice('SESSION_USER', 'SESSION_DEVICE')
            ctx.reply 200
        }
        session = Session.new(probe, users: [USER], devices: @devices)
        [request(session, "GET", "/current", token:), seen]
    end

    def manage method, path = nil, body: nil, user: USER,
            origin: "https://ciecet.net"
        app = ->(ctx) { @devices.manage(ctx, user, ctx.vars['APP_PATH']) }
        request(app, method, "/#{path}", body:, origin:)
    end

    def allow code, **opts
        manage("POST", "#{code}/allow", **opts)
    end

    def paired body = {"name" => "frame"}
        token = JSON.parse(pair(body).body)["token"]
        allow(JSON.parse(as_device(token)[0].body)["code"])
        token
    end

    def test_pair_gives_a_token_and_a_code
        res = pair
        assert_equal 200, res.status
        answer = JSON.parse(res.body)
        assert_match(/\A\h{64}\z/, answer["token"])
        assert_match(/\A[A-HJ-NP-Z2-9]{6}\z/, answer["code"])
        refute_equal answer["code"], JSON.parse(pair.body)["code"]
    end

    def test_bad_pair_requests
        [{}, {"name" => ""}, {"name" => "x" * 41}, {"name" => 3},
                {"name" => "f", "width" => 0},
                {"name" => "f", "height" => "400"},
                {"name" => "f", "format" => "gif"}].each { |body|
            assert_equal 400, pair(body).status, body.inspect
        }
        assert_equal 400, request(@devices, "POST", "/", body: [1]).status
        assert_equal 404, request(@devices, "PUT", "/").status
    end

    def test_the_log_shows_what_a_device_sent
        res = pair({"name" => "frame", "w" => 320, "height" => 240})
        assert_match(/pair: [A-Z0-9]{6} waits as {name: "frame", height: 240}, ignoring w; sent {"name":"frame","w":320,"height":240}/,
                res.errors)
        assert_match(/pair: refused; sent {"name":""}/,
                pair({"name" => ""}).errors)
        assert_equal 200, pair({"name" => "거실 액자"}).status
    end

    def test_waiting_device_gets_its_code
        answer = JSON.parse(pair.body)
        (res, seen) = as_device(answer["token"])
        assert_equal 403, res.status
        assert_equal({"code" => answer["code"]}, JSON.parse(res.body))
        assert_nil seen
    end

    def test_unknown_token
        (res, seen) = as_device("nonsense")
        assert_equal 401, res.status
        assert_equal "Bearer", res.headers["www-authenticate"]
        assert_nil seen
    end

    def test_allowed_device_acts_for_the_user
        token = paired({"name" => "frame", "width" => 800, "height" => 400,
                "format" => "jpeg"})
        (res, seen) = as_device(token)
        assert_equal 200, res.status
        assert_equal USER, seen['SESSION_USER']
        device = seen['SESSION_DEVICE']
        assert_equal ["frame", 800, 400, "jpeg"],
                device.values_at(:name, :width, :height, :format)
    end

    def test_allow_needs_this_site_and_a_waiting_code
        code = JSON.parse(pair.body)["code"]
        assert_equal 403, allow(code, origin: nil).status
        assert_equal 403, allow(code, origin: "https://example.com").status
        assert_equal 404, allow("AAAAAA").status
        assert_equal 200, allow(code).status
        assert_equal 404, allow(code).status
    end

    def test_listing
        answer = JSON.parse(pair({"name" => "new", "width" => 10}).body)
        token = paired({"name" => "mine"})
        as_device(token)
        list = JSON.parse(manage("GET").body)
        assert_equal [{"id" => answer["code"], "name" => "new",
                "width" => 10}], list["waiting"]
        assert_equal ["mine"], list["mine"].map { |d| d["name"] }
        assert_equal @clock.now.to_i, list["mine"][0]["last"]
        assert_equal [], JSON.parse(manage("GET", user: "b@x").body)["mine"]
    end

    # Not seen since the start (a restart): unused since then at least
    def test_listing_after_a_restart
        start = @clock.now
        paired({"name" => "mine"})
        @clock.now += 7200
        @devices = Devices.new("test", formats: %w(jpeg png), clock: @clock)
        @clock.now += 3600
        list = JSON.parse(manage("GET").body)
        assert_equal (start + 7200).to_i, list["mine"][0]["last"]
    end

    def test_a_device_keeps_its_code_as_its_id
        code = JSON.parse(pair.body)["code"]
        allow(code)
        mine = JSON.parse(manage("GET").body)["mine"]
        assert_equal [code], mine.map { |d| d["id"] }
    end

    def test_revoke
        token = paired
        id = JSON.parse(manage("GET").body)["mine"][0]["id"]
        assert_equal 403, manage("DELETE", id, origin: "https://x.com").status
        assert_equal 404, manage("DELETE", id, user: "b@example.com").status
        assert_equal 200, manage("DELETE", id).status
        assert_equal 401, as_device(token)[0].status
    end

    # Devices paired before ids were their codes keep their old ids
    def test_an_old_id_still_names_its_device
        old = {"id" => "0123abcd", "user" => USER, "name" => "old",
                "token_sha256" => "0" * 64}
        File.write(FILE, JSON.generate([old]))
        @devices = Devices.new("test", formats: %w(jpeg png), clock: @clock)
        assert_equal 200, manage("DELETE", "0123abcd").status
        assert_equal [], JSON.parse(manage("GET").body)["mine"]
    end

    def rename id, name, **opts
        manage("PUT", "#{id}/name", body: {"name" => name}, **opts)
    end

    def names list
        JSON.parse(manage("GET").body)[list].map { |d| d["name"] }
    end

    def test_a_waiting_device_keeps_its_new_name_once_allowed
        code = JSON.parse(pair.body)["code"]
        assert_equal 200, rename(code, "kitchen").status
        assert_equal ["kitchen"], names("waiting")
        allow(code)
        assert_equal ["kitchen"], names("mine")
        assert_equal 404, rename("AAAAAA", "x").status
    end

    def test_rename_a_paired_device
        token = paired
        id = JSON.parse(manage("GET").body)["mine"][0]["id"]
        assert_equal 404, rename(id, "x", user: "b@example.com").status
        assert_equal 403, rename(id, "x", origin: "https://x.com").status
        [nil, "", "x" * 41, 7].each { |name|
            assert_equal 400, rename(id, name).status
        }
        assert_equal 200, rename(id, "가" * 40).status
        assert_equal 200, rename(id, "거실 액자").status
        assert_equal "거실 액자", as_device(token)[1]['SESSION_DEVICE'][:name]
        @devices = Devices.new("test", formats: %w(jpeg png), clock: @clock)
        assert_equal ["거실 액자"], names("mine")
    end

    def test_unpair
        waiting = JSON.parse(pair.body)["token"]
        assert_equal 204, unpair(waiting).status
        assert_equal 401, as_device(waiting)[0].status

        token = paired
        assert_equal 204, unpair(token).status
        assert_equal 401, as_device(token)[0].status
        assert_equal 401, unpair(token).status
        assert_equal [], JSON.parse(File.read(FILE))
    end

    def test_a_code_lasts_ten_minutes
        token = JSON.parse(pair.body)["token"]
        @clock.now += Devices::CODE_AGE - 1
        assert_equal 403, as_device(token)[0].status
        @clock.now += 1
        assert_equal 401, as_device(token)[0].status
    end

    def test_at_most_twenty_wait
        first = JSON.parse(pair.body)["token"]
        Devices::WAITING.times { pair }
        assert_equal 401, as_device(first)[0].status
    end

    def test_paired_devices_survive_a_restart
        token = paired
        assert_equal 0600, File.stat(FILE).mode & 0777
        refute_includes File.read(FILE), token
        @devices = Devices.new("test", formats: %w(jpeg png), clock: @clock)
        assert_equal 200, as_device(token)[0].status
    end

    # What the app behind Session sees of a browser with this cookie
    def as_browser cookie, path = "/current"
        seen = nil
        probe = ->(ctx) {
            seen = ctx.vars.slice('SESSION_USER', 'SESSION_DEVICE')
            ctx.reply 200
        }
        session = Session.new(probe, users: [USER], devices: @devices)
        [request(session, "GET", path, cookie:), seen]
    end

    def test_a_browser_pairs_by_cookie
        assert_match %r{text/html}, request(@devices, "GET", "/").
                headers["content-type"]
        body = {"name" => "브라우저", "cookie" => true}
        assert_equal 403, request(@devices, "POST", "/", body:).status
        res = request(@devices, "POST", "/", body:,
                origin: "https://ciecet.net")
        assert_equal ["code"], JSON.parse(res.body).keys
        set = res.headers["set-cookie"]
        assert_match(/\Atest_device=\h{64}; Path=\/; Max-Age=\d+; HttpOnly; SameSite=Strict\z/,
                set)
        cookie = set[/test_device=\h{64}/]
        code = JSON.parse(res.body)["code"]
        assert_includes request(@devices, "GET", "/", cookie:).body,
                %(let code = "#{code}";)    # a reload shows the same code
        (res, seen) = as_browser(cookie)
        assert_nil seen
        assert_equal 403, res.status        # as a waiting token
        assert_equal({"code" => code}, JSON.parse(res.body))
        (res, seen) = as_browser(cookie, "/")
        assert_nil seen
        assert_equal "/pair", res.headers["location"]   # the app's page

        allow(code)
        assert_equal "/", request(@devices, "GET", "/", cookie:).
                headers["location"]
        (res, seen) = as_browser(cookie)
        assert_equal 200, res.status
        assert_equal USER, seen['SESSION_USER']
        assert_equal "브라우저", seen['SESSION_DEVICE'][:name]

        res = request(@devices, "DELETE", "/", cookie:)
        assert_equal 204, res.status
        assert_match(/\Atest_device=; Path=\/; Max-Age=0;/,
                res.headers["set-cookie"])
        (res, seen) = as_browser(cookie)
        assert_nil seen
        assert_equal 401, res.status        # as an unknown token, cleared
        assert_match(/\Atest_device=; Path=\/; Max-Age=0;/,
                res.headers["set-cookie"])

        # the app's page: as without the cookie, for the login
        sid = as_browser(cookie, "/")[0].headers["set-cookie"][/sid=\h+/]
        (res, seen) = as_browser("#{cookie}; #{sid}", "/")
        assert_equal 200, res.status
        assert_equal({}, seen)
    end

    def test_a_paired_browser_can_still_log_in
        res = request(@devices, "POST", "/",
                body: {"name" => "b", "cookie" => true},
                origin: "https://ciecet.net")
        cookie = res.headers["set-cookie"][/test_device=\h{64}/]
        allow(JSON.parse(res.body)["code"])
        (res, seen) = as_browser(cookie, "/current?o=login")
        assert_nil seen
        assert_equal 302, res.status

        # after the redirect: on to Google, not the app
        ENV['GOOGLE_CLIENT_ID'] ||= "test"
        sid = res.headers["set-cookie"][/sid=\h+/]
        assert res.headers["location"].end_with?("/current?o=login")
        (res, seen) = as_browser("#{cookie}; #{sid}", "/current?o=login")
        assert_nil seen
        assert_match %r{\Ahttps://accounts.google.com/}, res.headers["location"]

        # the frame goes on as the device until the login is done
        (_, seen) = as_browser("#{cookie}; #{sid}")
        assert_equal USER, seen['SESSION_USER']
    end

    # Not to the login: the app offers pairing besides it
    def test_without_a_token_the_app_gets_no_user
        seen = nil
        probe = ->(ctx) {
            seen = ctx.vars.slice('SESSION_USER', 'SESSION_DEVICE')
            ctx.reply 200
        }
        session = Session.new(probe, users: [USER], devices: @devices)
        res = request(session, "GET", "/current")
        assert_equal 302, res.status        # for the sid cookie only
        sid = res.headers["set-cookie"][/sid=\h+/]
        assert_equal 200, request(session, "GET", "/current", cookie: sid).
                status
        assert_equal({}, seen)
    end

    def test_without_devices_session_goes_to_the_login
        ENV['GOOGLE_CLIENT_ID'] ||= "test"
        session = Session.new(->(ctx) { ctx.reply 200 }, users: [USER])
        res = request(session, "GET", "/current")
        sid = res.headers["set-cookie"][/sid=\h+/]
        res = request(session, "GET", "/current", cookie: sid)
        assert_match %r{\Ahttps://accounts.google.com/}, res.headers["location"]
    end
end

#!/usr/bin/env ruby
# Album's sequence over time, on a clock the tests move by hand.
#
#   tools/test ruby test/album_test.rb
require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require 'json'
require 'rack'
require_relative '../album'
require_relative '../foldertree'
require_relative '../access'

class AlbumTest < Minitest::Test
    Clock = Struct.new(:now)
    INTERVAL = Album::INTERVAL

    # Each file holds its own path, so a photo answer shows which one it is
    def setup
        @dir = Dir.mktmpdir("album-test-")
        %w(a.jpg b.png sub/c.jpeg notes.txt
                .webapp/thumb/a.jpg sub/.hidden.jpg).each { |rel| put rel }
        @clock = Clock.new(Time.at(1_000_000))
        @tree = FolderTree.new(@dir)
        @album = Album.new(@tree, nil, clock: @clock, random: Random.new(1))
    end

    def teardown
        @tree.close
        FileUtils.rm_rf @dir
    end

    def put rel
        path = File.join(@dir, rel)
        FileUtils.mkdir_p File.dirname(path)
        File.write(path, rel)
    end

    def request method, path, user: "a@example.com", device: nil, **opts
        app = ->(ctx) {
            ctx.vars['SESSION_USER'] = user
            ctx.vars['SESSION_DEVICE'] = device
            @album.call(ctx)
        }
        Rack::MockRequest.new(WebApp::RackApp.new(app)).
                request(method, path, opts)
    end

    def get path, **opts
        request "GET", path, **opts
    end

    # Turns names in a folder on or off, as the config page does; answers
    # what the folder is like then
    def turn changes, folder = "", **opts
        JSON.parse(patch(JSON.generate(changes), folder, **opts).body)
    end

    def patch body, folder = "", origin: "http://album.test", **opts
        request "PATCH", "/config#{folder}", input: body,
                "HTTP_HOST" => "album.test", "HTTP_ORIGIN" => origin, **opts
    end

    def info path = "/current", **opts
        JSON.parse(get(path, **opts).body)
    end

    def test_first_request_starts_at_one
        first = info
        assert_equal 1, first["number"]
        assert_equal ["photo"], first["types"]
        assert_equal({"number" => 1, "remain" => INTERVAL, "kept" => 1},
                first["current"])
    end

    def test_moves_on_once_the_interval_has_passed
        info
        @clock.now += INTERVAL - 1
        assert_equal [1, 1], info["current"].values_at("number", "remain")
        @clock.now += 1
        assert_equal [2, INTERVAL],
                info["current"].values_at("number", "remain")
    end

    def test_waiting_remain_gives_the_next_number
        info
        [0, 0.5, 1, INTERVAL / 2.0, INTERVAL - 1, INTERVAL - 0.001].each { |e|
            @clock.now += e
            (number, remain) = info["current"].values_at("number", "remain")
            @clock.now += remain
            assert_equal 200, get("/#{number + 1}").status,
                    "answer #{e} s after a change"
        }
    end

    def test_one_step_however_long_nobody_asked
        info
        @clock.now += INTERVAL * 50
        assert_equal 2, info["number"]
    end

    def test_keeps_the_last_ten
        12.times { info; @clock.now += INTERVAL }
        assert_equal [13, 10], info["current"].values_at("number", "kept")
        assert_equal 404, get("/3").status
        assert_equal 13, info("/13")["number"]
        assert_equal 4, info("/4")["number"]
        assert_equal 404, get("/14").status
    end

    def test_accounts_have_their_own_numbers
        info
        @clock.now += INTERVAL
        assert_equal 2, info["number"]
        assert_equal 1, info(user: "b@example.com")["number"]
    end

    def test_picks_images_outside_dot_folders
        texts = 9.times.map { t = info["text"]; @clock.now += INTERVAL; t }
        assert_equal %w(a.jpg b.png sub/c.jpeg), texts.uniq.sort
    end

    # Told by the kernel, not by the test
    def test_new_and_moved_photos_show_up_by_themselves
        4.times { info; @clock.now += INTERVAL }
        put "new/d.jpg"
        assert_total 4
        assert_equal "new/d.jpg", info["text"]
        File.rename File.join(@dir, "sub"), File.join(@dir, "new/sub")
        assert_total 4, "/new", 2
        assert_equal 404, get("/config/sub").status
    end

    # Waits until the config page counts that many photos in the folder
    def assert_total all, folder = "", total = all
        deadline = Time.now + 5
        until (now = JSON.parse(patch("{}", folder).body)["total"]) == total
            flunk "#{now.inspect} photos in #{folder}" if Time.now > deadline
            sleep 0.05
        end
    end

    def test_a_deleted_photo_is_passed_over_at_once
        info
        %w(a.jpg b.png).each { |rel| File.delete File.join(@dir, rel) }
        5.times {
            assert_equal "sub/c.jpeg", info["text"]
            @clock.now += INTERVAL
        }
    end

    def test_photo_is_the_original_file
        text = info["text"]
        res = get("/1/photo")
        assert_equal text, res.body
        assert_match(/album: a@example.com browser: photo 1 "#{text}": the original, #{text.size} bytes/,
                res.errors)
        assert_equal 404, get("/2/photo").status
    end

    def test_bad_photo_queries
        info
        assert_equal 400, get("/1/photo?width=0").status
        assert_equal 400, get("/1/photo?height=x").status
        assert_equal 400, get("/1/photo?format=tiff").status
    end

    def test_no_photo_yet
        FileUtils.rm_rf Dir.children(@dir).map { |e| File.join(@dir, e) }
        assert_equal 404, get("/current").status
    end

    def test_picks_only_what_the_account_has_on
        turn({"." => false, "sub" => true})
        3.times {
            assert_equal "sub/c.jpeg", info["text"]
            @clock.now += INTERVAL
        }
        others = 9.times.map {
            text = info(user: "b@example.com")["text"]
            @clock.now += INTERVAL
            text
        }
        assert_equal %w(a.jpg b.png sub/c.jpeg), others.uniq.sort
    end

    def test_another_photo_follows_at_once_when_the_current_one_goes_off
        text = info["text"]
        (folder, name) = File.split(text)
        turn({name => false}, folder == "." ? "" : "/#{folder}")
        now = info
        refute_equal text, now["text"]
        assert_equal({"number" => 2, "remain" => INTERVAL, "kept" => 1},
                now["current"])
        assert_equal 404, get("/1").status
    end

    def test_a_kept_photo_going_off_takes_those_before_it_along
        texts = 3.times.map { t = info["text"]; @clock.now += INTERVAL; t }
        @clock.now -= INTERVAL
        (folder, name) = File.split(texts[1])
        turn({name => false}, folder == "." ? "" : "/#{folder}")
        now = info
        assert_equal [3, texts[2]], now.values_at("number", "text")
        assert_equal 1, now["current"]["kept"]
        assert_equal 404, get("/1").status
    end

    def test_numbers_go_on_after_all_were_off
        info
        turn({"." => false})
        assert_equal 404, get("/current").status
        turn({"." => true})
        assert_equal 2, info["number"]
    end

    def test_config_tells_what_is_on
        folder = turn({"sub" => false, "b.png" => false})
        assert_equal({
            "path" => [], "on" => true, "own" => false, "above" => true,
            "chosen" => 1, "total" => 3,
            "folders" => [{"name" => "sub", "on" => false, "own" => true,
                    "chosen" => 0, "total" => 1, "cover" => "sub/c.jpeg"}],
            "photos" => [{"name" => "a.jpg", "on" => true, "own" => false},
                    {"name" => "b.png", "on" => false, "own" => true}],
        }, folder)
        sub = turn({"c.jpeg" => true}, "/sub")
        assert_equal [["sub"], false, true, true, 1],
                sub.values_at("path", "on", "own", "above", "chosen")
        sub = turn({"." => nil}, "/sub")
        assert_equal [true, false], sub.values_at("on", "own")
    end

    def test_config_shows_the_whole_album_until_told_otherwise
        whole = ->(on) {
            turn({"." => on}).values_at("on", "own", "above", "chosen")
        }
        assert_equal [false, true, true, 0], whole.(false)
        assert_equal [true, false, true, 3], whole.(nil)
        assert_equal [true, true, true, 3], whole.(true)
    end

    def test_config_page_holds_the_folder_safely
        put "</script>.jpg"
        @tree.reread "<"
        res = get("/config")
        assert_equal 200, res.status
        assert_includes res.body, 'u003c/script>.jpg'
        assert_equal 1, res.body.scan("</script>").size
        assert_equal 200, get("/config/sub").status
        assert_equal 404, get("/config/none").status
        assert_equal 404, get("/config/.webapp").status
    end

    def test_config_takes_changes_only_from_its_page_and_of_what_is_there
        get "/config"
        assert_equal 403, patch('{".": false}', origin: "http://b.test").status
        assert_equal 403, patch('{".": false}', device: {id: "d"}).status
        assert_equal 403, get("/config", device: {id: "d"}).status
        assert_equal 404, patch('{"notes.txt": false}').status
        assert_equal 404, patch('{"../a.jpg": false}', "/sub").status
        assert_equal 400, patch('{"a.jpg": "no"}').status
        assert_equal 400, patch('[]').status
        assert_equal 400, patch('{').status
        assert_empty Dir.glob("**/.webapp/album/*", base: @dir)
    end

    # a@example.com is given sub, b@example.com is an admin
    def share
        admins = ["b@example.com"]
        @access = Access.new(@tree, admins:)
        @access.set "a@example.com", File.join(@dir, "sub"), true
        @album = Album.new(@tree, admins, clock: @clock)
    end

    def texts **opts
        9.times.map {
            text = info(**opts)["text"]
            @clock.now += INTERVAL
            text
        }.uniq.sort
    end

    def test_shows_only_what_the_account_may_read
        share
        assert_equal %w(sub/c.jpeg), texts
        assert_equal %w(a.jpg b.png sub/c.jpeg), texts(user: "b@example.com")
        assert_equal 404, get("/current", user: "c@example.com").status
    end

    def test_a_photo_no_longer_readable_is_gone_at_once
        share
        assert_equal "sub/c.jpeg", info["text"]
        @access.set "a@example.com", File.join(@dir, "sub"), nil
        assert_equal 404, get("/1/photo").status
        assert_equal 404, get("/current").status
    end

    def test_config_knows_only_what_the_account_may_read
        share
        folder = turn({})
        assert_equal [1, 1, ["sub"], []], [*folder.values_at("chosen",
                "total"), folder["folders"].map { |f| f["name"] },
                folder["photos"]]
        assert_equal 404, get("/config/a.jpg").status
        assert_equal 404, patch('{"a.jpg": false}').status
        turn({"." => false})
        assert_equal 404, get("/current").status
    end

    def test_an_account_that_may_read_no_photo_is_told_so
        share
        res = get("/", user: "c@example.com")
        assert_equal 200, res.status
        assert_includes res.body.dup.force_encoding("UTF-8"),
                "볼 수 있는 사진이 없습니다"
        refute_includes res.body, "<script>"
        %w(/config /devices).each { |path|
            assert_equal 403, get(path, user: "c@example.com").status
        }
        assert_includes get("/").body, "<script>"
        assert_includes get("/", user: "c@example.com",
                device: {id: "d", name: "frame"}).body, "<script>"
    end

    # It has them only turned off, so it needs the config page
    def test_an_account_with_all_photos_off_keeps_its_pages
        share
        turn({"." => false})
        assert_equal 404, get("/current").status
        assert_includes get("/").body, "<script>"
        assert_equal 200, get("/config").status
    end

    def test_page_asks_relative_to_the_album
        res = get("/")
        assert_equal 200, res.status
        assert_match %r{\Atext/html}, res.headers["content-type"]
        assert_includes res.body, 'const base = "";'
    end

    # An open page loads itself anew when an answer names another version
    def test_answers_name_the_version_of_the_page
        version = get("/").body[/const VERSION = "(.+)";/, 1]
        assert version
        assert_equal version, get("/current").headers["album-page"]
        assert_equal version, get("/1").headers["album-page"]
    end

    def test_without_a_user_the_page_offers_login_and_pairing
        res = get("/", user: nil)
        assert_equal 200, res.status
        assert_includes res.body, 'href="/pair"'
    end

    def test_bad_requests
        assert_equal 404, get("/01").status
        assert_equal 404, get("/current/photo").status
        assert_equal 404, get("/devices").status    # no device list given
        assert_equal 403, get("/current", user: nil).status
    end
end

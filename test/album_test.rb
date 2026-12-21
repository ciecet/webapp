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

class AlbumTest < Minitest::Test
    Clock = Struct.new(:now)
    INTERVAL = Album::INTERVAL

    # Each file holds its own path, so a photo answer shows which one it is
    def setup
        @dir = Dir.mktmpdir("album-test-")
        %w(a.jpg b.png sub/c.jpeg notes.txt
                .webapp/thumb/a.jpg sub/.hidden.jpg).each { |rel| put rel }
        @clock = Clock.new(Time.at(1_000_000))
        @album = Album.new(@dir, clock: @clock, random: Random.new(1))
    end

    def teardown
        FileUtils.rm_rf @dir
    end

    def put rel
        path = File.join(@dir, rel)
        FileUtils.mkdir_p File.dirname(path)
        File.write(path, rel)
    end

    def get path, user: "a@example.com"
        app = ->(ctx) {
            ctx.vars['SESSION_USER'] = user
            @album.call(ctx)
        }
        Rack::MockRequest.new(WebApp::RackApp.new(app)).get(path)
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

    def test_new_photos_show_up_after_a_day
        4.times { info; @clock.now += INTERVAL }
        put "d.jpg"
        refute_equal "d.jpg", info["text"]
        @clock.now += Album::LIST_AGE
        assert_equal "d.jpg", info["text"]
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

    def test_page_asks_relative_to_the_album
        res = get("/")
        assert_equal 200, res.status
        assert_match %r{\Atext/html}, res.headers["content-type"]
        assert_includes res.body, 'const base = "";'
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

#!/usr/bin/env ruby
# AppMap: which app gets a path, and what it sees of it.
#
#   tools/test ruby test/webapp_test.rb
require 'minitest/autorun'
require 'rack'
require_relative '../webapp'

class AppMapTest < Minitest::Test
    # An app that answers its name, and the base and the rest of the path
    def app name
        ->(ctx) {
            ctx.reply 200
            ctx.io.write [name, ctx.vars['BASE_PATH'].join("/"),
                    ctx.vars['APP_PATH'].join("/")].join(" ")
        }
    end

    def get map, path
        res = Rack::MockRequest.new(WebApp::RackApp.new(map)).get(path,
                "rack.errors" => StringIO.new)
        res.status == 200 ? res.body : res.status
    end

    def test_the_first_match_gets_the_path_below_its_own
        map = WebApp::AppMap.new("/a/b" => app("ab"), "/a" => app("a"))
        assert_equal "ab a/b c", get(map, "/a/b/c")
        assert_equal "a a c/d", get(map, "/a/c/d")
        assert_equal 404, get(map, "/b")
    end

    def test_an_app_at_the_root_gets_every_path
        map = WebApp::AppMap.new("/a" => app("a"), "/" => app("root"))
        assert_equal "a a b", get(map, "/a/b")
        assert_equal "root  b/c", get(map, "/b/c")
        assert_equal "root  ", get(map, "/")
    end

    def test_a_map_in_a_map
        map = WebApp::AppMap.new("/a" => WebApp::AppMap.new("/b" => app("b")))
        assert_equal "b a/b c", get(map, "/a/b/c")
    end
end

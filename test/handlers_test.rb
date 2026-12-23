#!/usr/bin/env ruby
# The servers: what they answer without asking the application. How they
# serve it is up to golden.rb.
#
#   tools/test ruby test/handlers_test.rb
require 'minitest/autorun'
require 'net/http'
require 'rbconfig'

class PumaTest < Minitest::Test
    PORT = 19010

    def setup
        @server = spawn(RbConfig.ruby, "-r", "#{__dir__}/../handlers", "-e",
                "WebApp::Puma.new(#{PORT}).run ->(_) { [200, {}, []] }",
                out: File::NULL, err: File::NULL)
    end

    def teardown
        Process.kill "TERM", @server
        Process.wait @server
    end

    def request method
        deadline = Time.now + 10
        begin
            Net::HTTP.start("127.0.0.1", PORT) { |http|
                http.request(Net::HTTPGenericRequest.new(method, false, true,
                        "/"))
            }
        rescue Errno::ECONNREFUSED
            raise if Time.now > deadline
            sleep 0.1
            retry
        end
    end

    def test_an_error_of_its_own_tells_the_client_nothing_about_the_server
        assert_equal "200", request("GET").code
        res = request("BOGUS")
        assert_equal "501", res.code
        assert_empty res.body.to_s
    end
end

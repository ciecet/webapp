#!/usr/bin/env ruby
# Serves the test application, checked by Rack::Lint.
#
#   ruby test/serve.rb MEDIA_DIR SERVER PORT  (SERVER: puma|sendfile|fastcgi|scgi|http)
require 'rack/lint'
require_relative '../handlers'
require_relative 'test_app'

$stdout.sync = true
$stderr.sync = true
app = Rack::ConditionalGet.new(WebApp::RackApp.new(TestApp.build(ARGV[0])))
port = Integer(ARGV[2])

case ARGV[1]
when "puma" then WebApp::Puma.new(port).run Rack::Lint.new(app)
when "sendfile"    # Puma, with nginx sending whole files
    WebApp::Puma.new(port).run Rack::Lint.new(Rack::Sendfile.new(app, "x-accel-redirect"))
when "fastcgi" then WebApp::FastCGI.new(port).run Rack::Lint.new(app)
when "scgi" then WebApp::SCGI.new(port).run Rack::Lint.new(app)
when "http" then WebApp::HTTP.new(port).run Rack::Lint.new(app)
else abort "unknown server: #{ARGV[1]}"
end

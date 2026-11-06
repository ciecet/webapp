#!/usr/bin/env ruby
# Serves the test application over FastCGI.
#
#   ruby test/serve.rb MEDIA_DIR PORT
ROOT = File.expand_path("..", __dir__)
Dir.chdir ROOT                  # webapp.rb loads mime.types from the cwd
$LOAD_PATH.unshift ROOT
require_relative 'test_app'

$stdout.sync = true
WebApp::Fastcgi.new(Integer(ARGV[1])).run TestApp.build(ARGV[0])

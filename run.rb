#!/usr/bin/env ruby
# Runs one instance: puts its application together from etc/site.rb and
# serves it. ROOT is the directory that holds app/, where this file is
# (/service in the container, see bin/service); etc/ and var/ there belong
# to the instance.
root = File.dirname(File.dirname(File.expand_path(__FILE__)))
etc = File.join(root, "etc")

# Secrets (see README): KEY=VALUE lines. Read first, since other files use
# them when loaded; variables already in the environment win.
File.foreach(File.join(etc, "secrets", "google.env")) { |l|
    next if l =~ /\A\s*(#|\z)/
    (k, v) = l.chomp.split("=", 2)
    ENV[k.strip] ||= v.to_s
}

# State that must survive restarts (sessions, keys) is the instance's
ENV['WEBAPP_STATE_DIR'] = File.join(root, "var")

# Files that may be deleted at any time (temporary files, caches) go to
# var/tmp; programs started from here, such as ImageMagick, inherit TMPDIR
tmp = File.join(root, "var", "tmp")
Dir.mkdir(tmp) unless Dir.exist?(tmp)
ENV['TMPDIR'] = tmp

# etc/site.rb requires the components next to this file by name
$LOAD_PATH.unshift __dir__

require 'webapp'
require 'handlers'

# Which feature is served at which path: etc/site.rb, whose last value is
# the application
site = File.join(etc, "site.rb")
map = TOPLEVEL_BINDING.eval(File.read(site), site)
# The paths there are below BASE_PATH (etc/service.env)
map = WebApp::AppMap.new(ENV['BASE_PATH'].to_s => map)
app = WebApp::RackApp.new(map)
app = Rack::ConditionalGet.new(app)     # 304 when a file hasn't changed
# Let nginx send whole files (X-Accel-Redirect). Needs the nginx config in
# handlers.rb and read access for nginx's user to the media tree.
# app = Rack::Sendfile.new(app, "x-accel-redirect")

$stdout.sync = true

# Server (handlers.rb has the matching nginx config for each)
WebApp::Puma.new(9000).run app
# WebApp::FastCGI.new(9000).run app
# WebApp::SCGI.new(9000).run app
# WebApp::HTTP.new(9000).run app

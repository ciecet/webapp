#!/usr/bin/env ruby
# Puts the application together and runs it: which feature is served at
# which path, and which server serves it. (Un)comment lines to connect a
# feature or to switch servers.

# Secrets (see README): KEY=VALUE lines. Read first, since other files use
# them when loaded; variables already in the environment win.
env = File.expand_path("~/.config/webapp/env")
File.foreach(env) { |l|
    next if l =~ /\A\s*(#|\z)/
    (k, v) = l.chomp.split("=", 2)
    ENV[k.strip] ||= v.to_s
} if File.file?(env)

require_relative 'webapp'
require_relative 'handlers'
require_relative 'session'
require_relative 'mediabrowser'
require_relative 'album'
require_relative 'devices'
require_relative 'chad'
# require_relative 'bedroomtv'      # Alexa: bedroom TV remote via IR
# require_relative 'webhook'        # TV power/volume via IR
# require_relative 'sendkin'        # web page to Kindle as PDF

users = ["ciecet@gmail.com", "okie9090@gmail.com", "someone@example.com"]
devices = Devices.new("album", formats: ImageConverter::FORMATS)
album = Album.new("/home/ciecet/media/picture", devices:)

map = WebApp::AppMap.new(
    "/media" => Session.new(MediaBrowser.new("/home/ciecet/media", users)),
    "/test" => Session.new(WebApp::Dump.new, users:),    # shows request details
    "/doc" => Session.new(WebApp::Dir.new("/home/ciecet/media/doc"), users:),
    "/album/pair" => devices,   # before "/album": AppMap takes the first match
    "/album" => Session.new(album, users:, devices:),   # photo frame
    "/chad" => Chad.new,
    # "/bedroomtv" => BedroomTv.new,
    # "/alexa" => WebHook.new,
    # "/sendkin" => SendKin.new,
)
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

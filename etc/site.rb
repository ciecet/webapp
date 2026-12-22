# What this instance serves: which feature at which path, and to whom.
# app/run.rb loads this file and serves its last value. Components are
# required by name from app/. (Un)comment lines to connect a feature.
# Directories used here must also be in etc/mounts.
require 'session'
require 'mediabrowser'
require 'album'
require 'devices'
require 'chad'
# require 'bedroomtv'      # Alexa: bedroom TV remote via IR
# require 'webhook'        # TV power/volume via IR
# require 'sendkin'        # web page to Kindle as PDF

# They may see everything here. Others may log in to /media and /album, to
# see what one of these gives them on the pages of /media.
users = ["someone@example.com"]
devices = Devices.new("album", formats: ImageConverter::FORMATS)
album = Album.new("/path/to/media/picture", users, devices:)

WebApp::AppMap.new(
    # Google returns every login here, also those of instances below a path
    "/oauth" => Session.new,
    "/media" => Session.new(MediaBrowser.new("/path/to/media", users)),
    "/test" => Session.new(WebApp::Dump.new, users:),    # shows request details
    "/doc" => Session.new(WebApp::Dir.new("/path/to/media/doc"), users:),
    "/album/pair" => devices,   # before "/album": AppMap takes the first match
    "/album" => Session.new(album, devices:),    # photo frame
    "/chad" => Chad.new,
    # "/bedroomtv" => BedroomTv.new,
    # "/alexa" => WebHook.new,
    # "/sendkin" => SendKin.new,
)

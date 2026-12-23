#!/usr/bin/env ruby
# Example: a second, LAN-only instance with its own map, over SCGI.
# Not in use; kept as a reference for wiring up another instance.
#
# nginx side (an existing LAN-only server block, e.g. listen 192.168.10.2:8081):
#     location / {
#         include scgi_params;
#         scgi_pass 127.0.0.1:9001;
#         allow 192.168.10.0/24;
#         deny all;
#     }
#
# Any other server works too, e.g. Puma as in run.rb with proxy_pass in
# nginx (see handlers.rb).
require_relative 'webapp'
require_relative 'handlers'
require_relative 'mediabrowser'

map = WebApp::AppMap.new(
    "/test" => WebApp::Dump.new,
    "/media" => MediaBrowser.new(
            FolderTree.new("/home/ciecet/private/video")),
    "/tmp" => MediaBrowser.new(
            FolderTree.new("/home/ciecet/private/tmp")),
)

$stdout.sync = true
WebApp::SCGI.new(9001).run WebApp::RackApp.new(map)

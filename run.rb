#!/usr/bin/ruby -Ku

$: << "."
require 'webapp'
require 'session'
require 'mediabrowser'
require 'sendkin'
require 'webhook'
require 'bedroomtv'
require 'chad'

users = ["ciecet@gmail.com", "okie9090@gmail.com", "someone@example.com"]

map = WebApp::AppMap.new \
    "/media" => Session.new(MediaBrowser.new("/home/ciecet/media", users)),
    "/test" => WebApp::Dump.new,
    "/doc" => Session.new(WebApp::Dir.new("/home/ciecet/media/doc"), users),
    "/chad" => Chad.new()
    #"/sendkin" => SendKin.new,
    #"/alexa" => WebHook.new(),

#WebApp::SCGI.new(9000).run map
WebApp::Fastcgi.new(9000).run map

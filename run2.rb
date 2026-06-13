#!/usr/bin/ruby -Ku

$: << "."
require 'webapp'
require 'session'
require 'mediabrowser'
require 'sendkin'
require 'webhook'
require 'bedroomtv'

map = WebApp::AppMap.new \
    "/test" => WebApp::Dump.new,
    "/media" => MediaBrowser.new("/home/ciecet/private/video"),
    "/tmp" => MediaBrowser.new("/home/ciecet/private/tmp")

WebApp::SCGI.new(9001).run map

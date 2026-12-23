#!/usr/bin/env ruby
# Makes MediaBrowser's image thumbnails ahead of time, so the browser doesn't
# wait for them on first view. Walks the given directories (default: the
# current one) and makes a thumbnail for each image that has none, or whose
# thumbnail is older than the image.
#
#   cd ~/media && ~/fun/webapp/src/mkthumbs.rb
#
# Symlinked directories are not followed; name one with a trailing slash
# (e.g. video/family/) to walk it.

require 'find'
require_relative 'thumbnail'

IMAGE = /\.(jpeg|jpg|png|gif|bmp)$/i

roots = ARGV.empty? ? ["."] : ARGV
made = skipped = failed = 0
Find.find(*roots) { |path|
    name = File.basename(path)
    # MediaBrowser doesn't list dot directories, and .webapp is one of them;
    # dot files are mostly macOS ._ leftovers, not images
    if name.start_with?(".") && !roots.include?(path)
        Find.prune if File.directory?(path)
        next
    end
    # nor does it list a name that is not UTF-8
    next unless name.valid_encoding? && name =~ IMAGE && File.file?(path)

    if Thumbnail.fresh?(path)
        skipped += 1
        next
    end

    Thumbnail.of path
    if Thumbnail.fresh?(path)
        made += 1
        puts path
    else
        failed += 1
        warn "failed: #{path}"
    end
}
puts "made #{made}, skipped #{skipped}, failed #{failed}"

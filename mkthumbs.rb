#!/usr/bin/env ruby
# Makes MediaBrowser's image thumbnails ahead of time, so the browser doesn't
# wait for them on first view. Walks the given directories (default: the
# current one) and makes a thumbnail for each image that has none, or whose
# thumbnail is not newer than the image.
#
#   cd ~/media && ~/fun/webapp/src/mkthumbs.rb
#
# Symlinked directories are not followed; name one with a trailing slash
# (e.g. video/family/) to walk it.
#
# The thumbnails must be the ones the "thumbnail" op of mediabrowser.rb makes:
# same images, same place, same convert.

require 'find'
require 'fileutils'

DATA = ".webapp"
IMAGE = /\.(jpeg|jpg|png|gif|bmp)$/i

roots = ARGV.empty? ? ["."] : ARGV
made = skipped = failed = 0
Find.find(*roots) { |path|
    name = File.basename(path)
    # MediaBrowser doesn't list dot directories, and DATA is one of them;
    # dot files are mostly macOS ._ leftovers, not images
    if name.start_with?(".") && !roots.include?(path)
        Find.prune if File.directory?(path)
        next
    end
    next unless name =~ IMAGE && File.file?(path)

    thumbdir = File.dirname(path)+"/#{DATA}/thumb"
    thumbfile = thumbdir+"/#{name}"
    if File.file?(thumbfile) && File.mtime(thumbfile) > File.mtime(path)
        skipped += 1
        next
    end

    FileUtils.mkdir_p(thumbdir)
    # write aside and rename, so the server never serves a half-written file
    # (the pid keeps it apart from the server's own .tmp- file)
    tmp = "#{thumbdir}/.tmp-#{Process.pid}-#{name}"
    # its own messages (an IMv7 deprecation warning on every call) are dropped;
    # a failure is reported below
    if system("convert", "-resize", "128x128", path, tmp, err: File::NULL)
        File.rename(tmp, thumbfile)
        made += 1
        puts path
    else
        File.unlink(tmp) rescue nil
        failed += 1
        warn "failed: #{path}"
    end
}
puts "made #{made}, skipped #{skipped}, failed #{failed}"

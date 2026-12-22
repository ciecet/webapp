#!/usr/bin/env ruby
# Thumbnail: made once, where MediaBrowser and mkthumbs.rb keep theirs.
#
#   tools/test ruby test/thumbnail_test.rb
require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require_relative '../thumbnail'

class ThumbnailTest < Minitest::Test
    def setup
        @dir = Dir.mktmpdir("thumbnail-test-")
        @image = File.join(@dir, "a.jpg")
        @thumb = File.join(@dir, ".webapp/thumb/a.jpg")
    end

    def teardown
        FileUtils.rm_rf @dir
    end

    def test_made_at_the_agreed_place_and_size
        system "magick", "-size", "400x200", "xc:red", @image, exception: true
        assert_equal @thumb, Thumbnail.of(@image)
        size = IO.popen(["magick", "identify", "-format", "%wx%h", @thumb],
                &:read)
        assert_equal "128x64", size
        assert_equal %w(a.jpg), Dir.children(File.dirname(@thumb))
    end

    def test_one_that_is_there_is_used
        FileUtils.mkdir_p File.dirname(@thumb)
        File.write @thumb, "made by another"
        assert_equal @thumb, Thumbnail.of(@image)
        assert_equal "made by another", File.read(@thumb)
    end

    def test_an_image_that_cannot_be_read_leaves_no_file
        File.write @image, "not an image"
        capture_subprocess_io { Thumbnail.of(@image) }
        assert_empty Dir.children(File.dirname(@thumb))
    end
end

#!/usr/bin/env ruby
# Thumbnail: made once for each state of an image, next to it.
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
        File.write @image, "not read"
        FileUtils.mkdir_p File.dirname(@thumb)
        File.write @thumb, "made before"
        assert_equal @thumb, Thumbnail.of(@image)
        assert_equal "made before", File.read(@thumb)
    end

    def test_made_again_for_an_image_changed_since
        color = -> {
            IO.popen(["magick", @thumb, "-format", "%[pixel:p{0,0}]", "info:"],
                    &:read)
        }
        system "magick", "-size", "4x4", "xc:red", @image, exception: true
        Thumbnail.of @image
        red = color.()
        system "magick", "-size", "4x4", "xc:blue", @image, exception: true
        File.utime(*[File.mtime(@thumb) + 1] * 2, @image)
        Thumbnail.of @image
        refute_equal red, color.()
    end

    def test_an_image_that_cannot_be_read_leaves_no_file
        File.write @image, "not an image"
        capture_subprocess_io { Thumbnail.of(@image) }
        assert_empty Dir.children(File.dirname(@thumb))
    end
end

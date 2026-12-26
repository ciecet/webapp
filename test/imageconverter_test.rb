#!/usr/bin/env ruby
# ImageConverter on small images made with ImageMagick.
#
#   tools/test ruby test/imageconverter_test.rb
require 'minitest/autorun'
require 'tmpdir'
require 'fileutils'
require 'open3'
require_relative '../imageconverter'

class ImageConverterTest < Minitest::Test
    def setup
        @dir = Dir.mktmpdir("imageconverter-test-")
        @converter = ImageConverter.new
        @jpeg = image("photo.jpg", "40x30")
    end

    def teardown
        FileUtils.rm_rf @dir
    end

    def image name, size, *opts
        path = File.join(@dir, name)
        system("magick", "-size", size, "xc:red", *opts, path) or raise
        path
    end

    # A JPEG carrying EXIF Orientation 6: shown turned 90° clockwise
    def rotated_jpeg name, size
        path = image(name, size)
        exif = "Exif\0\0" + ["MM", 42, 8, 1, 0x0112, 3, 1, 6, 0, 0].
                pack("a2nNnnnNnnN")
        data = File.binread(path)
        File.binwrite(path, data[0, 2] +
                [0xFFE1, exif.bytesize + 2].pack("nn") + exif + data[2..])
        path
    end

    # "WxH interlace exif-entries" of the image in data
    def describe data
        (out, status) = Open3.capture2("identify", "-format",
                "%wx%h %[interlace] %[EXIF:*]", "-",
                stdin_data: data, binmode: true)
        raise "identify failed" unless status.success?
        out.strip
    end

    def size_of data
        describe(data).split.first
    end

    def test_shrinks_to_fit_keeping_its_shape
        (data, type) = @converter.convert(@jpeg, width: 20, height: 20)
        assert_equal "20x15", size_of(data)
        assert_equal "image/jpeg", type
    end

    def test_never_enlarges
        (data, _) = @converter.convert(@jpeg, width: 800, height: 400)
        assert_equal "40x30", size_of(data)
    end

    def test_a_missing_side_is_free
        assert_equal "20x15", size_of(@converter.convert(@jpeg, width: 20)[0])
        assert_equal "20x15", size_of(@converter.convert(@jpeg, height: 15)[0])
    end

    def test_format
        png = image("pic.png", "20x20")
        assert_equal "image/png", @converter.convert(png, width: 10)[1]
        (data, type) = @converter.convert(png, format: "webp")
        assert_equal "image/webp", type
        assert_equal "20x20", size_of(data)
    end

    def test_turns_upright_before_fitting
        path = rotated_jpeg("rotated.jpg", "40x20")
        (data, _) = @converter.convert(path, width: 100, height: 30)
        assert_equal "15x30", size_of(data)
    end

    def test_baseline_jpeg_without_metadata
        path = image("progressive.jpg", "40x30", "-interlace", "Plane")
        assert_equal "40x30 JPEG", describe(File.binread(path))
        assert_equal "40x30 None", describe(@converter.convert(path,
                format: "jpeg")[0])
        path = rotated_jpeg("rotated.jpg", "40x20")
        assert_equal "20x40 None", describe(@converter.convert(path,
                format: "jpeg")[0])
    end

    # The sampling factors of each color component, e.g. "2x2,1x1,1x1"
    def sampling data
        (out, status) = Open3.capture2("identify", "-format",
                "%[jpeg:sampling-factor]", "-",
                stdin_data: data, binmode: true)
        raise "identify failed" unless status.success?
        out
    end

    def test_every_jpeg_is_ycbcr_420
        sources = {
            "1x2,1x1,1x1" => ["-sampling-factor", "1x2"],
            "1x1,1x1,1x1" => ["-sampling-factor", "1x1"],
            "1x1" => ["-colorspace", "Gray"],
            "1x1,1x1,1x1,1x1" => ["-colorspace", "CMYK"],
        }
        sources.each { |factors, opts|
            path = image("source.jpg", "40x30", *opts)
            assert_equal factors, sampling(File.binread(path))
            (data, _) = ImageConverter.new.convert(path, width: 20)
            assert_equal "2x2,1x1,1x1", sampling(data), factors
        }
    end

    # Three frames, the last one only half drawn
    def animated_gif name
        path = File.join(@dir, name)
        system("magick", "-delay", "25", "-size", "40x30", "xc:red",
                "xc:blue", "(", "-size", "20x30", "xc:green", "-page",
                "+0+0", ")", "-loop", "0", path) or raise
        path
    end

    # A converted GIF stays a GIF, but only its first frame
    def test_a_gif_gives_its_first_frame
        (data, type) = @converter.convert(animated_gif("moving.gif"),
                width: 20)
        assert_equal "image/gif", type
        (out, _) = Open3.capture2("magick", "-", "-format", "%wx%h ",
                "info:", stdin_data: data, binmode: true)
        assert_equal ["20x15"], out.split
    end

    def count_conversions
        count = 0
        convert = ->(*) { count += 1; sleep 0.1; "data#{count}" }
        @converter.stub(:magick, convert) { yield }
        count
    end

    def test_same_request_is_converted_once
        assert_equal 1, count_conversions {
            2.times.map {
                Thread.new { @converter.convert(@jpeg, width: 10) }
            }.each(&:join)
            @converter.convert(@jpeg, width: 10)
        }
    end

    def test_a_changed_file_is_converted_again
        assert_equal 2, count_conversions {
            @converter.convert(@jpeg, width: 10)
            File.utime(Time.now, Time.now + 60, @jpeg)
            @converter.convert(@jpeg, width: 10)
        }
    end

    def test_keeps_the_last_ten
        assert_equal 12, count_conversions {
            (1..11).each { |w| @converter.convert(@jpeg, width: w) }
            @converter.convert(@jpeg, width: 11)    # still there
            @converter.convert(@jpeg, width: 1)     # dropped, made again
        }
    end
end

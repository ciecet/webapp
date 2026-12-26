require 'open3'
require 'rack/mime'

# Converts images with ImageMagick: turned upright, shrunk to fit a size,
# written in a format. The last few results stay in memory, because the
# devices of an account ask for the same photo at about the same moment.
# One conversion runs at a time, which is what this small machine can
# afford.
class ImageConverter
    CACHED = 10
    FORMATS = %w(jpeg png webp)     # what clients may ask for, besides own

    # The JPEG that small decoders read: baseline, three color components,
    # color at half the width and height. Without these options ImageMagick
    # takes each of them from the source image.
    PLAIN_JPEG = %w(-interlace none -colorspace sRGB -type TrueColor
            -sampling-factor 4:2:0)

    def initialize
        @lock = Mutex.new           # guards @results
        @converting = Mutex.new
        @results = {}               # key => [data, type], least recent first
    end

    # [data, type]. A missing width or height leaves that side free, and a
    # missing format keeps the image's own. The image is never enlarged.
    def convert path, width: nil, height: nil, format: nil
        format ||= own_format(path)
        key = [path, File.mtime(path), width, height, format]
        cached(key) {
            [magick(path, width, height, format),
                    Rack::Mime.mime_type(".#{format}")]
        }
    end

    private

    def own_format path
        ext = File.extname(path).delete_prefix(".").downcase
        ext == "jpg" ? "jpeg" : ext
    end

    def cached key
        hit = recent(key)
        return hit if hit
        @converting.synchronize {
            # it may have been made while this one waited
            hit = recent(key)
            return hit if hit

            result = yield
            @lock.synchronize {
                @results[key] = result
                @results.shift while @results.size > CACHED
            }
            result
        }
    end

    # The cached result, now marked the most recent one
    def recent key
        @lock.synchronize {
            hit = @results.delete(key)
            @results[key] = hit if hit
        }
    end

    # [0] takes the first frame only (animated GIFs); "WxH>" only shrinks
    def magick path, width, height, format
        cmd = ["magick", "#{path}[0]", "-auto-orient"]
        cmd += ["-resize", "#{width}x#{height}>"] if width || height
        cmd << "-strip"
        cmd += PLAIN_JPEG if format == "jpeg"
        cmd << "#{format}:-"
        (data, err, status) = Open3.capture3(*cmd, binmode: true)
        raise "magick failed on #{path}: #{err.strip}" unless status.success?
        data
    end
end

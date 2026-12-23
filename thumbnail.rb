require 'fileutils'

# Small versions of images, at most 128x128, each kept next to its image as
# <folder>/.webapp/thumb/<name>, made when first asked for, and again when
# the image has changed since.
module Thumbnail
    DATA = ".webapp"
    IMAGE = /\.(jpeg|jpg|png|gif|bmp)$/i     # names of what counts as an image

    module_function

    # Where the image's thumbnail is, made or not
    def place path
        File.join(File.dirname(path), DATA, "thumb", File.basename(path))
    end

    # Path of the image's thumbnail. There is no such file if the image
    # can't be read.
    def of path
        thumb = place(path)
        return thumb if fresh?(path)

        FileUtils.mkdir_p File.dirname(thumb)
        # one at a time per folder
        File.open(File.join(File.dirname(thumb, 2), "lock"), "w") { |f|
            f.flock File::LOCK_EX
            # another request may have made it while this one waited
            make path, thumb unless fresh?(path)
        }
        thumb
    end

    # Whether the image has a thumbnail made since it last changed
    def fresh? path
        thumb = place(path)
        File.file?(thumb) && File.mtime(thumb) >= File.mtime(path)
    end

    # Written aside and renamed, so that nobody is sent a half-written file.
    # The name keeps its extension, which tells ImageMagick the format.
    def make path, thumb
        tmp = File.join(File.dirname(thumb), ".tmp-#{File.basename(thumb)}")
        if system("magick", path, "-resize", "128x128", tmp)
            File.rename tmp, thumb
        else
            FileUtils.rm_f tmp
        end
    end
end

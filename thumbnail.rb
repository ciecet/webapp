require 'fileutils'

# Small versions of images, at most 128x128, each kept next to its image as
# <folder>/.webapp/thumb/<name> and made when first asked for. That place,
# the size and the lock are an agreement on the file system: mediabrowser.rb
# and mkthumbs.rb keep to it too, so each finds what the others made.
module Thumbnail
    DATA = ".webapp"

    module_function

    # Path of the image's thumbnail. There is no such file if the image
    # can't be read.
    def of path
        data = File.join(File.dirname(path), DATA)
        thumb = File.join(data, "thumb", File.basename(path))
        return thumb if File.file?(thumb)

        FileUtils.mkdir_p File.dirname(thumb)
        # one at a time per folder
        File.open(File.join(data, "lock"), "w") { |f|
            f.flock File::LOCK_EX
            # another request may have made it while this one waited
            make path, thumb unless File.file?(thumb)
        }
        thumb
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

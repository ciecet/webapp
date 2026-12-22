require 'json'
require 'fileutils'

# What is on and what is off in a tree of folders, for each account. A file
# or folder is as its own setting says, else as the folder it is in; the
# root is as default says until it is set.
#
# The settings are kept next to what they are about, so that they go along
# when a folder is moved or renamed. <folder>/.webapp/<name>/<account> holds
# those of the folder itself (".") and of the files in it:
#
#   {".": true, "IMG_0012.jpg": false}
#
# They are read from there each time, so what a file says holds at once.
# Paths here are relative to the root, which is "." itself.
class FolderSettings
    DATA = ".webapp"
    ITSELF = "."

    def initialize root, name, default:
        @root = root
        @name = name
        @default = default
        @lock = Mutex.new       # one change at a time
    end

    def folder_on? account, folder
        own = own(account, folder)
        return own unless own.nil?
        folder == "." ? @default : folder_on?(account, File.dirname(folder))
    end

    def file_on? account, path
        (folder, name) = File.split(path)
        own = own(account, folder, name)
        own.nil? ? folder_on?(account, folder) : own
    end

    # The setting of a folder, or of the file name in it: true, false, or
    # nil for one that follows the folder above
    def own account, folder, name = ITSELF
        read(account, folder)[name]
    end

    # Those of files that are on, all of them in folder
    def select account, folder, files
        on = folder_on?(account, folder)
        others = read(account, folder).except(ITSELF).
                filter_map { |name, own| name if own != on }.to_set
        return on ? files : [] if others.empty?
        files.select { |file| others.include?(File.basename(file)) != on }
    end

    # on: as own answers it
    def set account, folder, name, on
        @lock.synchronize {
            settings = read(account, folder).except(name)
            settings[name] = on unless on.nil?
            write file(account, folder), settings
        }
    end

    private

    def file account, folder
        File.join(@root, folder, DATA, @name, account)
    end

    # An account that could name a file elsewhere has no settings
    def read account, folder
        return {} if account.nil? || account.include?("/")
        file = file(account, folder)
        return {} unless File.file?(file)
        settings = JSON.parse(File.read(file))
        raise JSON::ParserError, "not an object" unless settings.is_a?(Hash)
        settings.select { |_, on| on == true || on == false }
    rescue JSON::ParserError => e
        warn "FolderSettings: ignoring #{file}: #{e.message}"
        {}
    end

    # Written aside and renamed, so that nobody reads a half-written file
    def write file, settings
        return FileUtils.rm_f(file) if settings.empty?
        FileUtils.mkdir_p File.dirname(file)
        tmp = File.join(File.dirname(file), ".tmp-#{File.basename(file)}")
        File.write(tmp, JSON.pretty_generate(settings) + "\n")
        File.rename tmp, file
    end
end

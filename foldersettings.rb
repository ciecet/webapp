require 'json'
require 'fileutils'
require 'pathname'

# What is on and what is off in a tree of folders, for each account. A file
# or folder is as its own setting says, else as the folder it is in, and so
# on up to the top of the file system, also above the root. What nothing is
# set for is as default says.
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
    INDEX_AGE = 10*60           # for folders moved by hand

    def initialize root, name, default:
        @root = root
        # The folders above the root, the nearest first
        @above = Pathname.new(File.absolute_path(root)).ascend.drop(1).
                map(&:to_s)
        @name = name
        @default = default
        @lock = Mutex.new       # one change at a time
        @index = nil            # account => folders that have settings for it
        @indexed = nil
    end

    def folder_on? account, folder
        own = own(account, folder)
        own.nil? ? above(account, folder) : own
    end

    # What a folder without a setting of its own is as
    def above account, folder
        folder == "." ? root_follows(account) :
                folder_on?(account, File.dirname(folder))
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

    # Whether anything in folder, at any depth, has a setting that turns it
    # on
    def on_below? account, folder
        prefix = folder == "." ? "" : "#{folder}/"
        index.fetch(account, []).any? { |f|
            "#{f}/".start_with?(prefix) && read(account, f).value?(true)
        }
    end

    # Those with a setting somewhere
    def accounts
        index.select { |account, folders|
            folders.any? { |f| !read(account, f).empty? }
        }.keys.sort
    end

    # Every setting of an account, as [folder, name, on]
    def all account
        index.fetch(account, []).flat_map { |folder|
            read(account, folder).map { |name, on| [folder, name, on] }
        }
    end

    # on: as own answers it
    def set account, folder, name, on
        @lock.synchronize {
            settings = read(account, folder).except(name)
            settings[name] = on unless on.nil?
            write file(account, folder), settings
            if @index
                @index = @index.merge(
                        account => @index.fetch(account, []) | [folder])
            end
        }
    end

    private

    # What goes for a root without a setting of its own
    def root_follows account
        @above.each { |folder|
            own = own(account, folder)
            return own unless own.nil?
        }
        @default
    end

    def index
        @lock.synchronize {
            now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
            if !@index || now - @indexed >= INDEX_AGE
                @index = find
                @indexed = now
            end
            @index
        }
    end

    def find
        found = Hash.new { |h, account| h[account] = [] }
        folders.each { |folder|
            dir = File.join(@root, folder, DATA, @name)
            next unless File.directory?(dir)
            Dir.glob("*", base: dir) { |account| found[account] << folder }
        }
        found.default_proc = nil
        found
    end

    # The root and all below it. A link to a folder is followed, but not
    # one below it, which might lead round in a circle.
    def folders
        below = ->(folder) {
            Dir.glob("**/*/", base: File.join(@root, folder)).
                    map { |f| File.join(folder, f.chomp("/")) }
        }
        here = below.(".").map { |f| f.delete_prefix("./") }
        links = here.select { |f| File.symlink?(File.join(@root, f)) }
        [".", *here, *links.flat_map(&below)]
    end

    # folder is as elsewhere here, or the full path of one above the root
    def file account, folder
        File.join(File.absolute_path(folder, @root), DATA, @name, account)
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

require 'json'
require 'fileutils'
require 'pathname'
require_relative 'foldertree'

# What is on and what is off in a tree of folders, for each account. A file
# or folder is as its own setting says, else as the folder it is in, and so
# on up to the top of the FolderTree, also above the part of it given here.
# What nothing is set for is as default says.
#
# The settings are kept next to what they are about, so that they go along
# when a folder is moved or renamed. <folder>/.webapp/<name>/<account> holds
# those of the folder itself (".") and of the files in it:
#
#   {".": true, "IMG_0012.jpg": false}
#
# folder_on? and file_on? read them from there each time, so what a file
# says holds at once: ask them before handing something out. The others are
# for showing and counting many; they answer from the tree's memory, which
# has what was set here, but may be a moment behind a change made by hand.
#
# Paths here are relative to the root, which is "." itself.
class FolderSettings
    ITSELF = "."

    def initialize tree, name, default:
        @tree = tree
        @name = name
        @default = default
        @lock = Mutex.new       # one change at a time
        @saved = nil            # [records, what saved made of them]
    end

    def folder_on? account, folder
        nearest(up(folder)) { |f| read(account, f)[ITSELF] }
    end

    def file_on? account, path
        (folder, name) = File.split(path)
        own = read(account, folder)[name]
        own.nil? ? folder_on?(account, folder) : own
    end

    # The setting of a folder, or of the file name in it: true, false, or
    # nil for one that follows the folder above
    def own account, folder, name = ITSELF
        saved(account).dig(folder, name)
    end

    # What a folder without a setting of its own is as
    def above account, folder
        saved = saved(account)
        nearest(up(folder).drop(1)) { |f| saved.dig(f, ITSELF) }
    end

    # Those of files that are on, all of them in folder
    def select account, folder, files
        on = own(account, folder)
        on = above(account, folder) if on.nil?
        others = saved(account).fetch(folder, {}).except(ITSELF).
                filter_map { |name, own| name if own != on }.to_set
        return on ? files : [] if others.empty?
        files.select { |file| others.include?(File.basename(file)) != on }
    end

    # Whether anything in folder, at any depth, has a setting that turns it
    # on
    def on_below? account, folder
        prefix = folder == "." ? "" : "#{folder}/"
        saved_here(account).any? { |f, settings|
            "#{f}/".start_with?(prefix) && settings.value?(true)
        }
    end

    # Those with a setting somewhere
    def accounts
        saved_by_account.keys.reject { |a| saved_here(a).empty? }.sort
    end

    # Every setting of an account, as [folder, name, on]
    def all account
        saved_here(account).flat_map { |folder, settings|
            settings.map { |name, on| [folder, name, on] }
        }
    end

    # on: as own answers it
    def set account, folder, name, on
        @lock.synchronize {
            settings = read(account, folder).except(name)
            settings[name] = on unless on.nil?
            write file(account, folder), settings
        }
        @tree.reread folder
    end

    private

    # A folder and those above it, the nearest first. The ones above the
    # root go by their full paths.
    def up folder
        (Pathname.new(folder).ascend.map(&:to_s) | ["."]) + @tree.above
    end

    # What the first of folders that has a setting is set to
    def nearest folders
        folders.each { |folder|
            own = yield(folder)
            return own unless own.nil?
        }
        @default
    end

    # folder => its settings, of the folders that have any for the account
    def saved account
        saved_by_account.fetch(account, {})
    end

    def saved_here account
        saved(account).except(*@tree.above)
    end

    def saved_by_account
        records = @tree.records(@name)
        (from, saved) = @saved
        return saved if from.equal?(records)

        saved = {}
        records.each { |folder, texts|
            texts.each { |account, text|
                settings = parse(text, file(account, folder))
                next if settings.empty?
                (saved[account] ||= {})[folder] = settings
            }
        }
        @saved = [records, saved]
        saved
    end

    # folder is as elsewhere here, or the full path of one above the root
    def file account, folder
        File.join(File.absolute_path(folder, @tree.root), FolderTree::DATA,
                @name, account)
    end

    # An account that could name a file elsewhere has no settings
    def read account, folder
        return {} if account.nil? || account.include?("/")
        file = file(account, folder)
        return {} unless File.file?(file)
        parse(File.read(file), file)
    end

    def parse text, file
        settings = JSON.parse(text)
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

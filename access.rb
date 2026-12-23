require_relative 'foldersettings'

# Who may read what in a media tree. Admins may read all of it, and an
# account what is on for it or for "anyone", which stands for everybody,
# logged in or not. Nothing is on until it is turned on; what is on or off
# goes for all below it without a setting of its own (foldersettings.rb,
# kept in <folder>/.webapp/access/<account>).
#
# The tree (FolderTree, or a part of one) is what an app serves. What is on
# above a part goes for it too, so apps for different parts of one media
# tree agree. Paths here are those of the file system, at or below its root.
#
# readable? looks at the settings on the disk each time: ask it before a
# file is handed out. What lists or shows many takes them from the tree's
# memory (foldersettings.rb), and so does visible? for the folders on the
# way to something readable.
class Access
    ANYONE = "anyone"

    # admins: their accounts; without, everybody is one
    def initialize tree, admins: nil
        @tree = tree
        @root = tree.root
        @admins = admins
        @settings = FolderSettings.new(tree, "access", default: false)
    end

    def admin? user
        !@admins || @admins.include?(user)
    end

    def readable? user, path
        admin?(user) || [user, ANYONE].any? { |account| on?(account, path) }
    end

    # What goes for a file or folder by the settings of the account alone
    def on? account, path
        at(path) { |folder, name|
            name == "." ? @settings.folder_on?(account, folder) :
                    @settings.file_on?(account, File.join(folder, name))
        }
    end

    # Those of files, all of them in folder, that the user may read
    def select user, folder, files
        return files if admin?(user)
        files & [user, ANYONE].flat_map { |account|
            @settings.select(account, inside(folder), files)
        }
    end

    # Readable, or a folder on the way to something that is
    def visible? user, path
        readable?(user, path) || File.directory?(path) &&
                [user, ANYONE].any? { |account|
                    @settings.on_below?(account, inside(path))
                }
    end

    # Accounts with a setting somewhere
    def accounts
        @settings.accounts
    end

    # Where an account has a setting, and which: [path, on], by path
    def settings account
        files = @tree.files
        @settings.all(account).select { |folder, name, _|
            name == "." || files.fetch(folder, []).include?(name)
        }.map { |folder, name, on|
            [File.absolute_path(File.join(folder, name), @root), on]
        }.sort
    end

    # The setting of a file or folder for an account: true, false, or nil
    # for one that follows the folder above
    def own account, path
        at(path) { |folder, name| @settings.own(account, folder, name) }
    end

    def set account, path, on
        at(path) { |folder, name| @settings.set(account, folder, name, on) }
    end

    private

    # The folder whose settings have that of path, and the name it has there
    def at path
        File.directory?(path) ? yield(inside(path), ".") :
                yield(*File.split(inside(path)))
    end

    def inside path
        path = File.expand_path(path)
        return "." if path == @root
        unless path.start_with?("#{@root}/")
            raise ArgumentError, "#{path} is not in #{@root}"
        end
        path.delete_prefix("#{@root}/")
    end
end

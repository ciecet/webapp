require_relative 'foldersettings'

# Who may read what in a media tree. Admins may read all of it, and an
# account what is on for it or for "anyone", which stands for everybody,
# logged in or not. Nothing is on until it is turned on; what is on or off
# goes for all below it without a setting of its own (foldersettings.rb,
# kept in <folder>/.webapp/access/<account>).
#
# root is the folder an app serves. What is on above it goes for it too, so
# apps for different parts of one media tree agree. Paths here are those of
# the file system, at or below root.
class Access
    ANYONE = "anyone"

    # admins: their accounts; without, everybody is one
    def initialize root, admins: nil
        @root = File.expand_path(root)
        @admins = admins
        @settings = FolderSettings.new(@root, "access", default: false)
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
        @settings.all(account).map { |folder, name, on|
            [File.absolute_path(File.join(folder, name), @root), on]
        }.select { |path, _| File.exist?(path) }.sort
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

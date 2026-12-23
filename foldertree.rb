require 'pathname'
require_relative 'inotify'

# The folders below root, in memory: the names of the files in each, and
# the records in its .webapp/. All is read once, in the background from the
# start, and from then on a folder again whenever something in it changes
# (inotify.rb).
#
# So what it answers may be behind the disk, for a moment or, when very
# much changes at once, a little longer. It is there to find and to count.
# Whoever hands something out has to look at the disk before.
#
# Folders are called by their path below root, which is "." itself. What
# files and records have answered stays as it was; ask again for the news.
class FolderTree
    DATA = ".webapp"
    THUMBS = "thumb"        # in DATA, and no records (thumbnail.rb)
    GATHER = 0.1            # seconds: changes often come many in a row
    RETRY = 60              # seconds, after changes could not be followed
    ENTRIES = Inotify::CREATED | Inotify::DELETED | Inotify::MOVED_FROM |
            Inotify::MOVED_TO

    # linked: it is a link to a folder, or below one
    Folder = Struct.new(:files, :folders, :records, :watches, :linked)

    attr_reader :root

    def initialize root
        @root = File.expand_path(root)
        @folders = {}               # path => Folder
        @watched = {}               # watch => paths it tells about
        @lock = Mutex.new           # for one change of these at a time
        @inotify = Inotify.new
        @first = Thread.new { change { take_in "." } }
        @follower = Thread.new { @first.join; follow }
    end

    # folder => names of the files in it
    def files
        @first.join
        @files
    end

    # folder => account => text of <folder>/.webapp/<name>/<account>, of the
    # folders that have such a file
    def records name
        @first.join
        @records.fetch(name) { {}.freeze }
    end

    # Reads a folder again now. For whoever has just changed something in it
    # and can't wait to be told so.
    def reread folder
        @first.join
        change {
            # a new one comes with the folder it is in
            until folder == "." || @folders.key?(folder)
                folder = File.dirname(folder)
            end
            take_in folder
        }
    end

    # The same tree, seen from a folder below
    def below folder
        Part.new(self, folder)
    end

    # Folders above root that the records of go for it too: none
    def above
        []
    end

    def close
        @first.join
        @inotify.close
        @follower.join
    end

    # What is in one folder of a tree, called by the path below that folder
    class Part
        attr_reader :root

        def initialize tree, folder
            @tree = tree
            @folder = folder
            @root = File.join(tree.root, folder)
            # as the tree calls them => full path, the nearest first
            @above = [*Pathname.new(folder).ascend.drop(1).map(&:to_s), "."].
                    to_h { |f| [f, File.absolute_path(f, tree.root)] }
            @seen = {}
        end

        def files
            seen(:files, @tree.files) { |all| inside(all) }
        end

        # Also those of the folders above, by their full paths
        def records name
            seen(name, @tree.records(name)) { |all|
                inside(all).merge(all.slice(*@above.keys).
                        transform_keys(@above))
            }
        end

        def above
            @above.values
        end

        def reread folder
            @tree.reread(folder == "." ? @folder : "#{@folder}/#{folder}")
        end

        private

        def inside all
            prefix = "#{@folder}/"
            all.filter_map { |folder, held|
                if folder == @folder
                    [".", held]
                elsif folder.start_with?(prefix)
                    [folder.delete_prefix(prefix), held]
                end
            }.to_h
        end

        # What the block makes of all, made once until all is another
        def seen what, all
            (from, made) = @seen[what]
            return made if from.equal?(all)
            made = yield(all).freeze
            @seen[what] = [all, made]
            made
        end
    end

    private

    # Makes known what the block has changed
    def change
        @lock.synchronize {
            yield
            records = {}
            @folders.each { |folder, held|
                held.records.each { |name, texts|
                    (records[name] ||= {})[folder] = texts
                }
            }
            @files = @folders.transform_values(&:files).freeze
            @records = records.each_value(&:freeze)
        }
    end

    def follow
        change { start_over } if @unsure
        @unsure = false
        while @inotify.wait
            sleep GATHER
            change { follow_up @inotify.read }
        end
    rescue IOError
        # closed meanwhile
    rescue => e
        warn "FolderTree: reads #{@root} anew in #{RETRY} s: " +
                e.full_message(highlight: false)
        @unsure = true
        sleep RETRY
        retry
    end

    # A change only tells which folder to read again, not what is there now:
    # so it does no harm that it may be told late, or twice
    def follow_up changes
        return start_over if changes.any?(&:lost?)
        folders = changes.flat_map { |change|
            @watched.fetch(change.watch, []).each { |folder|

                # by the same name it may be another folder than before
                leave path(folder, change.name) if change.new?
            }
        }
        folders.uniq.each { |f| take_in f if @folders.key?(f) }
    end

    def start_over
        @watched.each_key { |watch| @inotify.unwatch watch }
        @watched = {}
        @folders = {}
        take_in "."
    end

    # Takes in a folder as it is on disk, and what is new below it
    def take_in folder, linked = false
        before = @folders[folder]
        now = look(folder, before ? before.linked : linked)
        return leave(folder) unless now

        @folders[folder] = now
        now.watches.each { |w| @watched[w] = @watched.fetch(w, []) | [folder] }
        if before
            (before.watches - now.watches).each { |w| unwatch w, folder }
            (before.folders - now.folders).each { |n| leave path(folder, n) }
        end
        now.folders.each { |name|
            inner = path(folder, name)
            next if @folders.key?(inner)
            take_in inner, now.linked || File.symlink?(full(inner))
        }
    end

    # Forgets a folder and all below it
    def leave folder
        before = @folders.delete(folder) or return
        before.watches.each { |watch| unwatch watch, folder }
        before.folders.each { |name| leave path(folder, name) }
    end

    # The watch stays while another path leads to the same folder, as when
    # it was moved
    def unwatch watch, folder
        @watched[watch] -= [folder]
        return unless @watched[watch].empty?
        @watched.delete watch
        @inotify.unwatch watch
    end

    # A folder as it is on disk, nil when there is none (any more). It is
    # watched first, so that nothing is missed in between.
    def look folder, linked
        dir = full(folder)
        watches = [@inotify.watch(dir, ENTRIES)]
        names = usable(folder, Dir.children(dir))
        folders = folders_in(dir) & names
        records = names.include?(DATA) ? records_in(dir, watches) : {}

        # a link below a link might lead round in a circle
        followed = folders.reject { |name|
            name == DATA || linked && File.symlink?(File.join(dir, name))
        }
        Folder.new((names - folders).sort.freeze, followed, records,
                watches.uniq, linked)
    rescue Errno::ENOENT, Errno::ENOTDIR
        nil
    rescue SystemCallError => e
        warn "FolderTree: leaving out #{folder}: #{e.message}"
        nil
    end

    # Those of names that a URL can have, and a regular expression can take
    def usable folder, names
        (usable, others) = names.partition(&:valid_encoding?)
        unless others.empty?
            warn "FolderTree: leaving out what is not named in UTF-8 in " +
                    "#{folder}: #{others.map(&:inspect).join(", ")}"
        end
        usable
    end

    # name => account => text
    def records_in dir, watches
        data = File.join(dir, DATA)
        watches << @inotify.watch(data, ENTRIES)
        (folders_in(data) - [THUMBS]).to_h { |name|
            [name, texts_in(File.join(data, name), watches)]
        }.reject { |_, texts| texts.empty? }
    rescue Errno::ENOENT, Errno::ENOTDIR
        {}
    end

    # The files whose names start with a dot are not finished yet
    def texts_in dir, watches
        watches << @inotify.watch(dir, ENTRIES | Inotify::WRITTEN)
        Dir.glob("*", base: dir).filter_map { |name|
            file = File.join(dir, name)
            [name, File.read(file)] if File.file?(file)
        }.to_h.freeze
    end

    # Also links to folders. The kernel lists folders as such, so no file
    # is looked at for this.
    def folders_in dir
        Dir.glob("*/", File::FNM_DOTMATCH, base: dir).
                map { |name| name.chomp("/") } - ["."]
    end

    def path folder, name
        folder == "." ? name : "#{folder}/#{name}"
    end

    def full folder
        folder == "." ? @root : File.join(@root, folder)
    end
end

require 'fiddle'
require 'io/wait'

# What changes in folders, as the kernel tells it (inotify(7)). Each folder
# is watched by itself, without what is in its subfolders. One Inotify
# takes any number of them.
class Inotify
    WRITTEN = 0x8           # a file, closed after it was written
    MOVED_FROM = 0x40
    MOVED_TO = 0x80
    CREATED = 0x100
    DELETED = 0x200
    LOST = 0x4000           # too many changes were waiting to be read

    # kinds: those above, or-ed; name: of the file or folder in the one
    # watched, "" for that one itself
    Change = Struct.new(:watch, :kinds, :name) {
        def new?
            kinds & (CREATED | MOVED_TO) != 0
        end

        def lost?
            kinds & LOST != 0
        end
    }

    NONBLOCK = 0x800
    CLOEXEC = 0x80000
    ONLYDIR = 0x1000000
    HEAD = 16               # bytes before the name in what is read

    module C
        def self.function name, *args
            Fiddle::Function.new(Fiddle.dlopen(nil)[name], args,
                    Fiddle::TYPE_INT)
        end

        INIT = function("inotify_init1", Fiddle::TYPE_INT)
        ADD = function("inotify_add_watch", Fiddle::TYPE_INT,
                Fiddle::TYPE_VOIDP, -Fiddle::TYPE_INT)
        REMOVE = function("inotify_rm_watch", Fiddle::TYPE_INT,
                Fiddle::TYPE_INT)
    end

    def initialize
        fd = C::INIT.call(NONBLOCK | CLOEXEC)
        raise SystemCallError.new("inotify", Fiddle.last_error) if fd < 0
        @io = IO.for_fd(fd, "rb")
    end

    # Tells changes of these kinds in the folder from now on; the number its
    # changes come with. A folder watched already keeps its number, also
    # when it was moved or is reached by another path.
    def watch path, kinds
        watch = C::ADD.call(@io.fileno, path, kinds | ONLYDIR)
        return watch if watch >= 0
        error = SystemCallError.new(path, Fiddle.last_error)
        raise error unless error.is_a?(Errno::ENOSPC)
        raise "no more folders can be watched, see " +
                "fs.inotify.max_user_watches: #{path}"
    end

    # Of a folder that was deleted the kernel has dropped it already
    def unwatch watch
        C::REMOVE.call(@io.fileno, watch)
    end

    # Waits for a change; false once closed
    def wait
        @io.wait_readable
        true
    rescue IOError
        false
    end

    # The changes told since the last time
    def read
        changes = []
        while (data = @io.read_nonblock(65536, exception: false)).is_a?(String)
            until data.empty?
                (watch, kinds, _, size) = data.unpack("iIII")
                name = data.byteslice(HEAD, size).delete("\0").
                        force_encoding(Encoding.find("filesystem"))
                changes << Change.new(watch, kinds, name)
                data = data.byteslice((HEAD + size)..)
            end
        end
        changes
    end

    def close
        @io.close
    end
end

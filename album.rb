require 'json'
require_relative 'webapp'

# Photo frame for browsers and paired devices; ALBUM-PROTOCOL.md has the
# requests. Each account gets its own numbered sequence of photos picked
# from a folder, a new one whenever INTERVAL has passed.
# Clients ask for the current number, look back through the last few, and
# fetch each photo.
#
# All of it lives in memory: after a restart the numbers start over at 1.
class Album
    KEPT = 10                               # numbers answered per account
    INTERVAL = 10*60                        # a new photo after this
    IMAGE = /\.(jpeg|jpg|png|gif|bmp)$/i    # as MediaBrowser shows them
    LIST_AGE = 24*60*60                     # walk the folder once a day
    TEXT_SIZE = 1024                        # bytes, as the protocol says

    # clock (anything with now) and random are there for the tests
    def initialize dir, clock: Time, random: Random
        @folder = File.expand_path(dir)
        @clock = clock
        @random = random
        @lock = Mutex.new
        @sequences = {}     # user => {history: [[number, path], ...], changed:}
        @photos = []
        @listed = nil
    end

    def call ctx
        user = ctx.vars['SESSION_USER'] or raise WebApp::Forbidden, "no user"
        (history, remain) = sequence(user)

        case ctx.vars['APP_PATH']
        in ["current"]
            raise WebApp::NotFound, "no photo yet" if history.empty?
            describe ctx, history.last, history, remain
        in [/\A[1-9]\d*\z/ => n]
            describe ctx, entry(history, n), history, remain
        in [/\A[1-9]\d*\z/ => n, "photo"]
            WebApp::File.new(File.join(@folder, entry(history, n)[1])).call ctx
        else
            raise WebApp::NotFound, "no such album request"
        end
    end

    private

    # The account's sequence as of now, moved on first if the interval has
    # passed: [history, remain]. history is [[number, path], ...], oldest
    # first; it stays empty while the folder has no photo.
    def sequence user
        @lock.synchronize {
            now = @clock.now
            seq = (@sequences[user] ||= {history: [], changed: nil})
            due = !seq[:changed] || now - seq[:changed] >= INTERVAL
            if due && (path = pick(seq[:history]))
                last = seq[:history].last
                seq[:history] << [last ? last[0] + 1 : 1, path]
                seq[:history].shift if seq[:history].size > KEPT
                seq[:changed] = now
            end
            elapsed = seq[:changed] ? now - seq[:changed] : 0
            [seq[:history].dup, [(INTERVAL - elapsed).ceil, 1].max]
        }
    end

    # A photo not in the history, unless there are no others
    def pick history
        photos = photo_list
        (photos - history.map(&:last)).sample(random: @random) ||
                photos.sample(random: @random)
    end

    # Paths below the folder. Walking the whole tree takes a while, so the
    # list is kept for a day.
    def photo_list
        now = @clock.now
        if !@listed || now - @listed >= LIST_AGE
            @photos = scan
            @listed = now
        end
        @photos
    end

    # glob leaves out dot entries, which MediaBrowser hides too; .webapp
    # holds its thumbnails
    def scan
        Dir.glob("**/*", base: @folder).grep(IMAGE)
    end

    def entry history, n
        history.assoc(n.to_i) or raise WebApp::NotFound, "photo #{n} not kept"
    end

    def describe ctx, entry, history, remain
        (number, path) = entry
        ctx.reply 200, "Content-Type: application/json"
        ctx.io.write JSON.generate({
            number: number,
            text: text(path),
            types: ["photo"],
            current: {number: history.last[0], remain: remain,
                    kept: history.size},
        })
    end

    # File names need not be valid UTF-8, but JSON must be
    def text path
        s = path.dup.force_encoding("UTF-8").scrub
        s.byteslice(0, TEXT_SIZE).scrub("")
    end
end

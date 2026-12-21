require 'json'
require_relative 'webapp'
require_relative 'imageconverter'
require_relative 'albumpage'

# Photo frame for browsers and paired devices; ALBUM-PROTOCOL.md has the
# requests. Each account gets its own numbered sequence of photos picked
# from a folder, a new one whenever INTERVAL has passed.
# Clients ask for the current number, look back through the last few, and
# fetch each photo. The album itself (GET <album>) is the page for browsers,
# in albumpage.rb.
#
# All of it lives in memory: after a restart the numbers start over at 1.
class Album
    KEPT = 10                               # numbers answered per account
    INTERVAL = 10                           # a new photo after this; a few
                                            # minutes, once it is all built
    IMAGE = /\.(jpeg|jpg|png|gif|bmp)$/i    # as MediaBrowser shows them
    LIST_AGE = 24*60*60                     # walk the folder once a day
    TEXT_SIZE = 1024                        # bytes, as the protocol says

    # The default clock: seconds that never go back, unlike Time.now when
    # the system clock is set back. A client that waited current.remain then
    # always finds the next number.
    module Monotonic
        def self.now
            Process.clock_gettime(Process::CLOCK_MONOTONIC)
        end
    end

    # devices (Devices) are listed and allowed from the album's pages;
    # clock (anything with now) and random are there for the tests
    def initialize dir, devices: nil, clock: Monotonic, random: Random
        @folder = File.expand_path(dir)
        @devices = devices
        @clock = clock
        @random = random
        @lock = Mutex.new
        @sequences = {}     # user => {history: [[number, path], ...], changed:}
        @photos = []
        @listed = nil
        @converter = ImageConverter.new
    end

    def call ctx
        path = ctx.vars['APP_PATH']
        base = ctx.vars['BASE_PATH'].map { |s| "/#{s}" }.join
        login = ctx.vars['SESSION_HTML'].to_s
        user = ctx.vars['SESSION_USER']
        if !user && path.empty?
            ctx.reply 200, "Content-Type: text/html; charset=utf-8"
            ctx.io.write AlbumPage.entrance(base, login)
            return
        end
        raise WebApp::Forbidden, "no user" unless user
        return manage_devices(ctx, user, path.drop(1)) if path[0] == "devices"

        (history, remain) = sequence(user)
        case path
        in []
            ctx.reply 200, "Content-Type: text/html; charset=utf-8"
            ctx.io.write AlbumPage.html(base, login,
                    device: ctx.vars['SESSION_DEVICE'])
        in ["current"]
            raise WebApp::NotFound, "no photo yet" if history.empty?
            describe ctx, history.last, history, remain
        in [/\A[1-9]\d*\z/ => n]
            describe ctx, entry(history, n), history, remain
        in [/\A[1-9]\d*\z/ => n, "photo"]
            photo ctx, *entry(history, n)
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

    # Pairing is a browser's job: a device can't allow others
    def manage_devices ctx, user, path
        raise WebApp::NotFound, "no devices here" unless @devices
        if ctx.vars['SESSION_DEVICE']
            raise WebApp::Forbidden, "devices are managed from a browser"
        end
        @devices.manage ctx, user, path
    end

    # The original as is, unless the query or the device's pairing asks for
    # a size or a format; each comes from the query first. Each photo sent
    # goes to the log: who asked, and what they got.
    def photo ctx, number, rel
        path = File.join(@folder, rel)
        device = ctx.vars['SESSION_DEVICE']
        paired = device || {}
        width = size(ctx, "width") || paired[:width]
        height = size(ctx, "height") || paired[:height]
        format = ctx.queries["format"] || paired[:format]
        if format && !ImageConverter::FORMATS.include?(format)
            raise WebApp::BadRequest, "format #{format}"
        end
        raise WebApp::NotFound, "#{path} is gone" unless File.file?(path)

        who = device ? "device #{device[:id]} #{device[:name].inspect}" :
                "browser"
        sent = "album: #{ctx.vars['SESSION_USER']} #{who}: photo #{number} " +
                "#{rel.inspect}"
        unless width || height || format
            ctx.log "#{sent}: the original, #{File.size(path)} bytes"
            return WebApp::File.new(path).call(ctx)
        end

        start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        (data, type) = @converter.convert(path, width:, height:, format:)
        took = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
        ctx.log "#{sent}: #{width}x#{height} #{format || "own format"}, " +
                "#{data.bytesize} bytes in #{took.round(2)}s"
        ctx.reply 200, "Content-Type: #{type}"
        ctx.io.write data
    end

    def size ctx, name
        v = ctx.queries[name] or return nil
        raise WebApp::BadRequest, "#{name} #{v}" unless v =~ /\A[1-9]\d{0,8}\z/
        v.to_i
    end

    # File names need not be valid UTF-8, but JSON must be
    def text path
        s = path.dup.force_encoding("UTF-8").scrub
        s.byteslice(0, TEXT_SIZE).scrub("")
    end
end

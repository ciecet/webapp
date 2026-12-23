require 'json'
require_relative 'webapp'
require_relative 'imageconverter'
require_relative 'albumpage'
require_relative 'albumconfigpage'
require_relative 'access'
require_relative 'foldersettings'
require_relative 'thumbnail'

# Photo frame for browsers and paired devices; ALBUM-PROTOCOL.md has the
# requests. Each account gets its own numbered sequence of photos picked
# from a folder, a new one whenever INTERVAL has passed.
# Clients ask for the current number, look back through the last few, and
# fetch each photo. The album itself (GET <album>) is the page for browsers,
# in albumpage.rb.
#
# Only photos the account may read (access.rb) and has on are picked. It
# turns them on and off at <album>/config, in albumconfigpage.rb. An account
# that may read none is told so, and can do nothing else here.
#
# The sequences live in memory: after a restart the numbers start over at 1.
class Album
    KEPT = 10                               # numbers answered per account
    INTERVAL = 10                           # a new photo after this; a few
                                            # minutes, once it is all built
    IMAGE = /\.(jpeg|jpg|png|gif|bmp)$/i    # as MediaBrowser shows them
    TEXT_SIZE = 1024                        # bytes, as the protocol says

    # The default clock: seconds that never go back, unlike Time.now when
    # the system clock is set back. A client that waited current.remain then
    # always finds the next number.
    module Monotonic
        def self.now
            Process.clock_gettime(Process::CLOCK_MONOTONIC)
        end
    end

    # tree (FolderTree, or a part of one) has the photos; admins, accounts
    # as for MediaBrowser, may read every photo, nil for everybody; devices
    # (Devices) are listed and allowed from the album's pages; clock
    # (anything with now) and random are there for the tests
    def initialize tree, admins, devices: nil, clock: Monotonic, random: Random
        @tree = tree
        @devices = devices
        @access = Access.new(tree, admins:)
        @clock = clock
        @random = random
        @lock = Mutex.new
        # user => {number:, history: [[number, path], ...], changed:}
        @sequences = {}
        @files = nil        # of the tree, what @photos was made of
        @photos = {}        # folder => paths of the photos in it
        @scope = FolderSettings.new(tree, "album", default: true)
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
        # a paired device keeps its page, for when it gets photos again
        if path.empty? && !ctx.vars['SESSION_DEVICE'] && !photos_for?(user)
            ctx.reply 200, "Content-Type: text/html; charset=utf-8"
            ctx.io.write AlbumPage.no_photos(user, login)
            return
        end
        if %w(devices config).include?(path[0]) && !photos_for?(user)
            raise WebApp::Forbidden, "no photos for #{user}"
        end
        return manage_devices(ctx, user, path.drop(1)) if path[0] == "devices"
        if path[0] == "config"
            return configure(ctx, user, path.drop(1), base, login)
        end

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
            photo ctx, entry(history, n)[1], "photo #{n}"
        else
            raise WebApp::NotFound, "no such album request"
        end
    end

    private

    # The account's sequence as of now, moved on first if the interval has
    # passed or the current photo is no longer shown: [history, remain].
    # history is [[number, path], ...], oldest first; it is empty while the
    # account has no photo to show.
    def sequence user
        @lock.synchronize {
            now = @clock.now
            seq = (@sequences[user] ||=
                    {number: 0, history: [], changed: nil})
            drop_not_shown user, seq[:history]
            due = seq[:history].empty? || now - seq[:changed] >= INTERVAL
            if due && (path = pick(user, seq[:history]))
                seq[:number] += 1
                seq[:history] << [seq[:number], path]
                seq[:history].shift if seq[:history].size > KEPT
                seq[:changed] = now
            end
            elapsed = seq[:changed] ? now - seq[:changed] : 0
            [seq[:history].dup, [(INTERVAL - elapsed).ceil, 1].max]
        }
    end

    # A photo deleted, turned off or no longer readable is kept no longer,
    # nor are those before it: the numbers kept are always in a row, up to
    # the current one
    def drop_not_shown user, history
        last = history.rindex { |_, path| !shown?(user, path) }
        history.shift(last + 1) if last
    end

    # Whether the photo is there for the user as things are on the disk
    # now, which the photo list may be a moment behind
    def shown? user, path
        File.file?(full(path)) && @scope.file_on?(user, path) &&
                readable?(user, path)
    end

    def readable? user, path
        @access.readable?(user, full(path))
    end

    def full path
        File.join(@tree.root, path)
    end

    # The photo list without what the user may not read
    def readable_list user
        photo_list.to_h { |folder, paths|
            [folder, readable(user, folder, paths)]
        }
    end

    def readable user, folder, paths
        @access.select(user, full(folder), paths)
    end

    # Whether the user has any business here: an admin, or an account that
    # may read some photo, shown or not
    def photos_for? user
        @access.admin?(user) || @lock.synchronize {
            photo_list.any? { |folder, paths|
                readable(user, folder, paths).any?
            }
        }
    end

    # A photo not in the history, unless there are no others
    def pick user, history
        photos = chosen(user)
        [photos - history.map(&:last), photos].each { |from|
            path = from.shuffle(random: @random).find { |photo|
                shown?(user, photo)
            }
            return path if path
        }
        nil
    end

    def chosen user
        readable_list(user).flat_map { |folder, paths|
            @scope.select(user, folder, paths)
        }
    end

    # The photos of the tree, by the folder each is in. Dot entries are left
    # out, as in MediaBrowser's lists.
    def photo_list
        files = @tree.files
        return @photos if files.equal?(@files)

        @files = files
        @photos = files.reject { |folder, _| folder.match?(%r{(\A|/)\.[^/]}) }.
                sort_by { |folder, _| folder == "." ? [] : folder.split("/") }.
                to_h { |folder, names|
            photos = names.grep(IMAGE).reject { |n| n.start_with?(".") }
            photos.map! { |n| "#{folder}/#{n}" } unless folder == "."
            [folder, photos]
        }.reject { |_, photos| photos.empty? }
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

    # Where a logged-in user turns photos on and off, at the path of a
    # folder or a photo below <album>/config. A folder's page shows what is
    # in it, and changes it with PATCH {name: on, ...}, where "." names the
    # folder itself, and on is true, false, or null to follow the folder
    # above. A photo is there to look at, large or as a thumbnail.
    def configure ctx, user, path, base, login
        if ctx.vars['SESSION_DEVICE']
            raise WebApp::Forbidden, "photos are chosen from a browser"
        end
        rel = path.empty? ? "." : path.join("/")
        case ctx.env['REQUEST_METHOD']
        when "GET"
            if @lock.synchronize { photo?(user, rel) }
                return preview(ctx, rel)
            end
            folder = @lock.synchronize { listing(user, rel) }
            ctx.reply 200, "Content-Type: text/html; charset=utf-8",
                    "Cache-Control: no-cache"
            ctx.io.write AlbumConfigPage.html(base, login, folder)
        when "PATCH"
            ctx.require_same_site
            changes = config_changes(ctx)
            folder = @lock.synchronize {
                changes.each { |name, on| turn user, rel, name, on }
                listing(user, rel)
            }
            ctx.log "album: #{user} set #{changes} in #{rel.inspect}"
            ctx.reply 200, "Content-Type: application/json"
            ctx.io.write JSON.generate(folder)
        else
            raise WebApp::NotFound, "no such config request"
        end
    end

    def config_changes ctx
        changes = JSON.parse(ctx.content.to_s)
        unless changes.is_a?(Hash) &&
                changes.values.all? { |on| [true, false, nil].include?(on) }
            raise WebApp::BadRequest, "not {name: true, false or null, ...}"
        end
        changes
    rescue JSON::ParserError => e
        raise WebApp::BadRequest, "bad JSON: #{e.message}"
    end

    # Whether there is such a photo, for all the user is to know
    def photo? user, path
        photo_list[File.dirname(path)]&.include?(path) && readable?(user, path)
    end

    # Only what the photo list has can be turned on or off, so no name leads
    # out of the folder
    def turn user, folder, name, on
        path = [folder, name].reject { |s| s == "." }.join("/")
        if path.empty?
            @scope.set user, ".", ".", on
        elsif photo?(user, path)
            @scope.set user, *File.split(path), on
        elsif below(path, readable_list(user).values.flatten).any?
            @scope.set user, path, ".", on
        else
            raise WebApp::NotFound, "no photo or folder #{path.inspect}"
        end
    end

    # What the config page shows of a folder. chosen and total count the
    # photos in it and below; on tells what the folder itself is set to,
    # which goes for all in it without a setting of their own; own tells
    # that on is such a setting, and above what it is without one: as the
    # folder above, and for the root as anything not set, on.
    def listing user, folder
        photos = below(folder, readable_list(user).values.flatten)
        if photos.empty? && folder != "."
            raise WebApp::NotFound, "no photos in #{folder.inspect}"
        end
        chosen = below(folder, chosen(user))
        chosen_in = chosen.group_by { |path| subfolder(path) }
        photos_in = photos.group_by { |path| subfolder(path) }
        here = photos_in.delete(nil) || []
        chosen_here = chosen_in.fetch(nil, []).to_set
        own = @scope.own(user, folder)
        above = @scope.above(user, folder)
        on = own.nil? ? above : own
        {
            path: folder == "." ? [] : folder.split("/"),
            on: on,
            own: !own.nil?,
            above: above,
            chosen: chosen.size,
            total: photos.size,
            folders: photos_in.map { |name, inside|
                path = folder == "." ? name : "#{folder}/#{name}"
                setting = @scope.own(user, path)
                {
                    name: name,
                    on: setting.nil? ? on : setting,
                    own: !setting.nil?,
                    chosen: chosen_in.fetch(name, []).size,
                    total: inside.size,
                    cover: inside.first,
                }
            },
            photos: here.map { |name|
                {
                    name: name,
                    on: chosen_here.include?(name),
                    own: !@scope.own(user, folder, name).nil?,
                }
            },
        }
    end

    # Those of photos in the folder or below it, as paths from there
    def below folder, photos
        return photos if folder == "."
        prefix = "#{folder}/"
        photos.filter_map { |path|
            path.delete_prefix(prefix) if path.start_with?(prefix)
        }
    end

    # nil for a photo that is in no subfolder
    def subfolder path
        (name, slash) = path.partition("/")
        name unless slash.empty?
    end

    def preview ctx, rel
        return photo(ctx, rel, "preview") unless ctx.queries["o"] == "thumbnail"
        WebApp::File.new(Thumbnail.of(full(rel))).call ctx
    end

    # The original as is, unless the query or the device's pairing asks for
    # a size or a format; each comes from the query first. Each photo sent
    # goes to the log: who asked, what for, and what they got.
    def photo ctx, rel, purpose
        path = full(rel)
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
        sent = "album: #{ctx.vars['SESSION_USER']} #{who}: #{purpose} " +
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

require "rexml/document"
require 'rexml/xpath'
require_relative 'webapp'
require_relative 'textpager'
require_relative 'access'
require_relative 'thumbnail'
require_relative 'mediapage'

class MediaBrowser
    # per-directory app data: access/ (see access.rb), thumb/, lock
    DATA = ".webapp"
    # never served or listed (.cache is the old name of DATA)
    HIDDEN = [DATA, ".cache"]

    # Serves the files of tree, a FolderTree. admins may read all of them
    # and give access to others (access.rb); without them, everybody is one.
    def initialize tree, admins=nil
        @source = tree.root
        @access = Access.new(tree, admins:)
    end

    def call ctx
        user = ctx.vars['SESSION_USER']
        names = ctx.vars['APP_PATH'] - HIDDEN
        path = ([@source]+names).join("/")
        admin = @access.admin?(user)
        # all in a folder with a signed link goes with it
        all = admin || ctx.vars['LINK_GRANTED']
        unless all || names.empty? || @access.visible?(user, path)
            raise WebApp::Forbidden, "Access denied for user:#{user}"
        end
        invitee = asked_invitee(ctx) if admin
        page = MediaPage.new(@access, @source, ctx.vars['BASE_PATH'], names,
                invitee)

        op = ctx.queries["o"] || usual_op(path)
        case op
        when "static"
            WebApp::File.new(path).call ctx
        when "text"
            WebApp::File.new(path, "text/plain").call ctx
        when "raw"
            WebApp::File.new(path, "application/octet-stream").call ctx
        when "textpager"
            TextPager.new(path).call ctx
        when "playlist", "playlistlow"
            visible = ->(path) { all || @access.visible?(user, path) }
            play ctx, path, visible, op == "playlistlow"
        when "ac"
            raise WebApp::Forbidden, "Unauthorized" unless invitee
            set_access ctx, invitee, path, names
            ctx.reply 200, "Content-Type: text/html; charset=utf-8"
            ctx.io.write page.settings
        when "browse"
            entries = listable(path)
            entries = readable(user, path, entries) unless admin
            reply_page ctx, page.folder(entries, admin,
                    ctx.vars['SESSION_HTML'])
        when "thumbnail"
            unless File.file?(path)
                raise WebApp::NotFound, "Invalid thumbnail path"
            end
            WebApp::File.new(Thumbnail.of(path), "image/jpeg").call ctx
        when "browsepodcast"
            reply_page ctx, page.podcast(episodes(File.read(path).chomp))
        when "remote"
            url = File.read(path).chomp
            # guess content-type and stream
            ctx.reply 302, %(Location: #{url})
        when nil
            raise WebApp::NotFound, "Invalid path"
        else
            raise WebApp::BadRequest, "Unknown operation:#{op}"
        end
    end

    private

    # What a link to path without "o" does, nil when there is no such path
    def usual_op path
        if File.file?(path)
            case path
            when /\.pod$/; "browsepodcast"
            when /\.url$/; "remote"
            when /\.txt$/i; "textpager"
            else; "static" end
        elsif File.directory?(path)
            "browse"
        end
    end

    # The account whose access an admin's page is about, if any
    def asked_invitee ctx
        invitee = ctx.queries["invitee"]
        invitee if invitee == 'anyone' ||
                invitee =~ /\A[a-zA-Z0-9._-]+@[a-zA-Z0-9.-]+\z/
    end

    def set_access ctx, invitee, path, names
        ctx.require_same_site
        unless File.exist?(path)
            raise WebApp::NotFound, "no #{path} to give access to"
        end
        modes = {"on" => true, "off" => false, "follow" => nil}
        on = modes.fetch(ctx.queries['m']) {
            raise WebApp::BadRequest, "access #{ctx.queries['m'].inspect}"
        }
        @access.set invitee, path, on
        ctx.log "media: #{ctx.vars['SESSION_USER']} set the access of " +
                "#{invitee} to #{names.join("/").inspect}: " +
                "#{ctx.queries['m']}"
    end

    # The names in a folder that can be listed
    def listable folder
        # no URL can have a name that is not UTF-8
        (Dir.new(folder).sort - [".", ".."] - HIDDEN).find_all { |e|
            e.valid_encoding? && File.exist?(folder+"/"+e)
        }
    end

    # Those of entries that the user may read, or that lead to such
    def readable user, folder, entries
        (folders, files) = entries.partition { |e|
            File.directory?(folder+"/"+e)
        }
        entries & (folders.find_all { |e|
            @access.visible?(user, folder+"/"+e)
        } + @access.select(user, folder, files))
    end

    # Streams all mp3s at path or below it as one
    def play ctx, path, visible, low
        list = +""
        each_mp3(path, visible) { |mp3f|
            list << mp3f << "\n"
        }
        raise WebApp::NotFound, "No mp3 to play" if list.empty?

        ctx.reply 200,
            "Cache-Control: no-cache",
            "Pragma: no-cache",
            "Connection: close",
            "Content-Type: audio/mpeg"

        lowopt = ("-q 0 -V 0" if low)
        ctx.stream WebApp::PipeBody.new(
            "mpg123 -s --list - | lame -r --vbr-new #{lowopt} - -", input: list)
    end

    # Each mp3 at path or below it. Of a folder, only the entries that
    # visible.(path) lets through and that are named in UTF-8, as in its
    # listing.
    def each_mp3 path, visible, &proc
        if File.file?(path)
            if path =~ /\.mp3$/i
                yield path
            end
        end

        if File.directory?(path)
            (Dir.new(path).sort - [".", ".."]).each { |ent|
                next unless ent.valid_encoding? && visible.(path+"/"+ent)
                each_mp3 path+"/"+ent, visible, &proc
            }
        end
    end

    # [title, url of its sound] of each episode in the podcast at url
    def episodes url
        REXML::XPath.match(feed(url).root, "//item").map { |e|
            REXML::XPath.match(e, 'title/text()|enclosure/@url').map(&:value)
        }.find_all { |found| found.size == 2 }
    end

    # The RSS document at url
    def feed url
        # curl without a shell, so the URL can't run commands; -f: an HTTP
        # error is a failure; -L: go on to where the feed has moved
        body = IO.popen(["curl", "-sfL", "--max-time", "30", url], "rb", &:read)
        raise WebApp::BadGateway, "No answer from #{url}" unless $?.success?

        xml = REXML::Document.new(body)
        unless %w(rss RDF).include?(xml.root&.name)
            raise WebApp::BadGateway, "No feed at #{url}"
        end
        xml
    rescue REXML::ParseException
        raise WebApp::BadGateway, "No feed at #{url}"
    end

    def reply_page ctx, html
        ctx.reply 200,
            "Cache-Control: no-cache",
            "Pragma: no-cache",
            "Connection: close",
            "Content-Type: text/html"
        ctx.io.puts html
    end
end

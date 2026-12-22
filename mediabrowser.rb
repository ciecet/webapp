require "rexml/document"
require 'rexml/xpath'
require 'fileutils'
require 'stringio'
require_relative 'util'
require_relative 'webapp'
require_relative 'textpager'
require_relative 'signedlink'
require_relative 'settingbox'
require_relative 'access'

class MediaBrowser
    # per-directory app data: access/ (see access.rb), thumb/, lock
    DATA = ".webapp"
    # never served or listed (.cache is the old name of DATA)
    HIDDEN = [DATA, ".cache"]

    SETTINGS_STYLE = <<~CSS
        /* as high for any number of settings: nothing below may move when a
           click adds one */
        #settings { margin-top: 6px; padding: 1px; height: 7em;
                overflow: auto; }
        #settings:empty::before { content: "직접 정한 것이 없습니다"; }
        #settings a { color: inherit; }
        #settings .setting { pointer-events: none; }
    CSS

    # admins may read all of src and give access to others (access.rb);
    # without them, everybody is one
    def initialize src=".", admins=nil
        @source = src
        @access = Access.new(src, admins:)
    end

    # Each mp3 at path or below it. Of a folder, only the entries that
    # visible.(path) lets through, as in its listing.
    def each_mp3 path, visible, &proc
        if File.file?(path)
            if path =~ /\.mp3$/i
                yield path
            end
        end

        if File.directory?(path)
            (Dir.new(path).sort - [".", ".."]).each { |ent|
                next unless visible.(path+"/"+ent)
                each_mp3 path+"/"+ent, visible, &proc
            }
        end
    end

    # The access of an account to a file or folder: accessScript shows it,
    # and what follows from it for the boxes below. kind: "crumb" for a
    # folder in the page's path, "entry" for what is listed.
    def checkbox hostpath, urlpath, account, kind
        %(<label class="setting #{kind}" data-own="#{
            @access.own(account, hostpath)}" data-url="/#{urlpath
            }"><input type="checkbox"></label> )
    end

    # What a link to a folder needs, to stay with the account that the access
    # page is about
    def access_query account
        "?invitee=#{account.to_http}" if account
    end

    # Every setting of an account, each with a link to the page that has its
    # checkbox
    def settingList account, bp
        items = @access.settings(account).map { |path, on|
            names = path.delete_prefix(File.expand_path(@source)).split("/") -
                    [""]
            page = File.directory?(path) ? names : names[0..-2]
            %(<div><span class="setting own"><input type="checkbox" disabled#{
                " checked" if on}></span> <a href="/#{
                (bp+page).join("/").to_http}#{access_query(account)}">#{
                names.empty? ? "HOME" : names.join("/").to_html}</a></div>)
        }
        items.join
    end

    def accessScript account
        %{<script type="text/javascript">
            #{SettingBox::SCRIPT}
            const rootOn = #{@access.on?(account, @source)};

            // Each box as it is set, else as the folder above it
            function showAccess ()
            {
                let on = rootOn;
                for (const l of document.querySelectorAll(".crumb")) {
                    on = showBox(l, on);
                }
                for (const l of document.querySelectorAll(".entry")) {
                    showBox(l, on);
                }
            }

            function showBox (label, above)
            {
                const own = label.dataset.own;
                const on = own ? own === "true" : above;
                label.above = above;
                showSetting(label.firstElementChild, on, own !== "");
                return on;
            }

            async function setAccess (label, setting)
            {
                label.dataset.own = setting ?? "";
                showAccess();
                const m = setting === null ? "follow" : setting ? "on" : "off";
                const res = await fetch(label.dataset.url +
                        "?o=ac&invitee=#{account}&m=" + m, {method: "POST"});
                if (res.ok) {
                    document.getElementById("settings").innerHTML =
                            await res.text();
                    return;
                }
                alert("저장하지 못했습니다: " + res.status);
                location.reload();
            }

            for (const l of document.querySelectorAll(".crumb, .entry")) {
                onSetting(l.firstElementChild, () => l.above,
                        (setting) => setAccess(l, setting));
            }
            showAccess();
        </script>}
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

    # href that opens path (decoded, no leading "/") without login, for
    # players outside the browser (see signedlink.rb)
    def signed_href path, op=nil
        "/#{path.to_http}?#{SignedLink.query(path, op)}"
    end

    def audioPlayer
        %{
            <script type="text/javascript">
                function playAudio(url) {
                    p = document.getElementById("audioframe");
                    ihtml = '<audio id="audioplayer" style="width:100%;" controls="controls" preload="auto" autoplay="autoplay" src="'+url+'"></audio>';
                    p.innerHTML = ihtml;
                    p.style.visibility = "visible";

                    p = document.getElementById("audioplayer");
                    p.play();
                    return false;
                }
            </script>
            <div style="z-index:9998;visibility:hidden;background-color:rgba(255,255,255,0.7);position:fixed;bottom:2%;left:2%;right:2%;overflow:hidden;" id="audioframe"></div>
        }.htrim 
    end

    def call ctx
        op = ctx.queries["o"]
        ap = ctx.vars['APP_PATH'] - HIDDEN
        bp = ctx.vars['BASE_PATH']
        hostpath = ([@source]+ap).join("/")
        privileged = false
        invitee = nil

        user = ctx.vars['SESSION_USER']
        if @access.admin?(user)
            privileged = true
            invitee = ctx.queries["invitee"]
            if invitee && !(invitee == 'anyone' ||
                    invitee =~ /\A[a-zA-Z0-9.]+@[a-zA-Z0-9.]+\z/)
                invitee = nil
            end
        else
            unless ap.empty? || ctx.vars['LINK_GRANTED'] ||
                    @access.visible?(user, hostpath)
                raise WebApp::Forbidden, "Access denied for user:#{user}"
            end
        end

        unless op
            if File.file?(hostpath)
                op = case hostpath
                when /\.pod$/; "browsepodcast"
                when /\.url$/; "remote"
                when /\.txt$/i; "textpager"
                else; "static" end
            elsif File.directory?(hostpath)
                op = "browse"
            end
        end
        raise WebApp::NotFound, "Invalid path" unless op

        case op
        when "static"
            WebApp::File.new(hostpath).call ctx
        when "text"
            WebApp::File.new(hostpath, "text/plain").call ctx
        when "raw"
            WebApp::File.new(hostpath, "application/octet-stream").call ctx
        when "textpager"
            TextPager.new(hostpath).call ctx
        when "playlist", "playlistlow"
            visible = ->(path) {
                privileged || ctx.vars['LINK_GRANTED'] ||
                        @access.visible?(user, path)
            }
            list = +""
            each_mp3(hostpath, visible) { |mp3f|
                list << mp3f << "\n"
            }
            raise WebApp::NotFound, "No mp3 to play" if list.empty?

            ctx.reply 200,
                "Cache-Control: no-cache",
                "Pragma: no-cache",
                "Connection: close",
                "Content-Type: audio/mpeg"

            lowopt = ("-q 0 -V 0" if op == "playlistlow")
            ctx.stream WebApp::PipeBody.new(
                "mpg123 -s --list - | lame -r --vbr-new #{lowopt} - -", input: list)
        when "ac"
            raise WebApp::Forbidden, "Unauthorized" unless invitee
            ctx.require_same_site
            unless File.exist?(hostpath)
                raise WebApp::NotFound, "no #{hostpath} to give access to"
            end
            modes = {"on" => true, "off" => false, "follow" => nil}
            on = modes.fetch(ctx.queries['m']) {
                raise WebApp::BadRequest, "access #{ctx.queries['m'].inspect}"
            }
            @access.set invitee, hostpath, on
            ctx.log "media: #{user} set the access of #{invitee} to " +
                    "#{ap.join("/").inspect}: #{ctx.queries['m']}"
            ctx.reply 200, "Content-Type: text/html; charset=utf-8"
            ctx.io.write settingList(invitee, bp)
        when "browse"
            out = StringIO.new
            out << "<!DOCTYPE html><html><head><meta http-equiv='content-type' content='text/html; charset=UTF-8' /><meta name='viewport' content='width=device-width, minimum-scale=1.0, maximum-scale=1.0, user-scalable=no'/><title>"
            out << ap.join(" / ").to_html
            out << %(</title></head><body style='font-size:150%;'>)

            out << %(<div style='position:absolute;top:20px;right:20px;float:right;text-align:right;background-color:rgba(255,255,255,0.7);'>)
            if privileged
                out << %([<a href="?#{"invitee=anyone" unless invitee}">#{invitee ? "-" : "+"}</a>])
            end
            out << %(#{ctx.vars['SESSION_HTML']}</div>)

            if invitee
                out << "<style>#{SettingBox::STYLE}#{SETTINGS_STYLE}</style>"
                out << "<div style='background-color:orange;padding:10px;'>"
                out << %{Access control for <b>#{invitee.to_html}</b>.<br/>(change to: <input type='text' name='invitee' onchange='window.location.replace("?invitee="+value);'></input> }
                (@access.accounts - [invitee]).each { |e|
                    out << %(<a href="?invitee=#{e.to_http}">#{e.to_html}</a> )
                }
                out << %{)<div id="settings">#{settingList(invitee, bp)}</div></div>}
            end

            to = access_query(invitee)
            out2 = []
            out2 << %(<a href="/#{bp.join("/").to_http}#{to}">HOME</a>)
            ap.each_index { |i|
                p = (bp+ap[0..i]).join("/").to_http
                if invitee
                    check = checkbox(([@source]+ap[0..i]).join("/"), p, invitee,
                            "crumb")
                end
                out2 << %(#{check}<a href="/#{p}#{to}">#{ap[i].to_html}</a>)
            }
            out << %(<h2>#{out2.join(" / ")}</h2>)

            entries = (Dir.new(hostpath).sort - [".", ".."] - HIDDEN).find_all { |e| File.exist?(hostpath+"/"+e) }
            unless privileged
                (folders, files) = entries.partition { |e|
                    File.directory?(hostpath+"/"+e)
                }
                entries &= folders.find_all { |e|
                    @access.visible?(user, hostpath+"/"+e)
                } + @access.select(user, hostpath, files)
            end
            dirs = entries.find_all {|e| File.directory?(hostpath+"/"+e) ||
                    e =~ /\.(pod|url)$/i }
            images = entries.find_all {|e| e =~ /\.(jpeg|jpg|png|gif|bmp)$/i }
            mp3s = entries.find_all {|e| e=~ /\.mp3$/i }
            txts = entries.find_all {|e| e=~ /\.txt$/i }
            etc = entries - dirs - images - mp3s - txts

            dirs.each { |e|
                next if e =~ /^\./
                p = (bp+ap+[e]).join("/").to_http
                if invitee
                    check = checkbox(hostpath+"/#{e}", p, invitee, "entry")
                end
                out << %(<b>[DIR]</b> #{check}<a href="/#{p}#{to}">#{e.to_html}</a><br>)
            }

            out << %{
            <script type="text/javascript">
                imagePaths = [ #{images.map{|e|([""]+bp+ap+[e]).join("/").to_http.inspect}.join(", ")} ];
                imageNames = [ #{images.map{|e|"'"+e.to_html.gsub("'","\\'")+"'"}.join(", ")} ];
                var imageIndex = -1;
                function showImage(i) {
                    d = document.getElementById("imageframe");
                    if (i < 0 || i >= imagePaths.length) {
                        d.innerHTML = "";
                        d.style.visibility = "hidden";
                        imageIndex = -1;
                        return;
                    }
                    imageIndex = i;

                    ihtml = "";
                    ihtml +="<div style='position:absolute;left:2%;top:2%;width:96%;height:96%;background:url("+imagePaths[i]+"?o=thumbnail);background-size:contain;background-repeat:no-repeat;background-position:center center;background-origin:content-box;'></div>";
                    ihtml += "<div style='position:absolute;left:2%;top:2%;width:96%;height:96%;text-align:center;background:url("+imagePaths[i]+");background-size:contain;background-repeat:no-repeat;background-position:center center;background-origin:content-box;'>";
                    ihtml += "<center><a style='color:white;background-color:rgba(0,0,0,0.5);' href='"+imagePaths[i]+"'>"+imageNames[i]+"</a></center></div>";
                    ihtml += "<div style='width:60%;height:90%;position:absolute;top:10%;left:20%;' onclick='showImage(-1);'></div>";
                    ihtml += "<div style='width:20%;height:100%;position:absolute;left:0%;' onclick='showImage("+(i-1)+");'></div>";
                    ihtml += "<div style='width:20%;height:100%;position:absolute;right:0%;' onclick='showImage("+(i+1)+");'></div>";
                    d.innerHTML = ihtml;
                    d.style.visibility = "visible";
                }
                document.addEventListener('keydown', function (evt) {
                    if (evt.key === 'ArrowLeft') {
                        showImage(imageIndex - 1);
                    } else if (evt.key === 'ArrowRight') {
                        showImage(imageIndex + 1);
                    }
                });
            </script>
            <div style="z-index:9999;visibility:hidden;background-color:rgba(0,0,0,0.5);position:fixed;top:0%;bottom:0%;left:0%;right:0%;overflow:hidden;" id="imageframe"></div>
            }.htrim if images.size > 0
            images.each_index { |i|
                e = images[i]
                p = (bp+ap+[e]).join("/").to_http
                abr = e[0...-4]
                if abr.length > 12
                    abr[12..-1] = ""
                end
                #out << %(<div style="position:relative;float:left;height:130px;overflow:hidden;" title="#{e.to_html}"><a href="?p=#{p}">)
                if invitee
                    check = checkbox(hostpath+"/#{e}", p, invitee, "entry")
                    space = %(<span style="display:inline-block;width:22px;"></span> )
                end
                out << %{
                    <div style="position:relative;float:left;height:130px;overflow:hidden;" title="#{e.to_html}">
                        <a onclick="showImage(#{i});">
                            <image style="padding:1px;" src="/#{p}?o=thumbnail"></image>
                        </a>
                        <div style="color:black;font-size:12px;position:absolute;top:3px;left:3px;">#{space}#{abr.to_html}</div>
                        <div style="font-size:12px;position:absolute;top:2px;left:2px;">#{check}<a href="/#{p}" style="color:white;text-decoration:none">#{abr.to_html}</a></div>
                    </div>
                }.htrim
            }
            out << %(<div style="clear:both;"></div>)

            out << audioPlayer if mp3s.size > 0
            if mp3s.size > 1
                d = (bp+ap).join("/")
                # a signed link plays the whole folder to whoever has it, so
                # only an admin gets one
                playall = ->(o) {
                    privileged ? signed_href(d, o) : "/#{d.to_http}?o=#{o}"
                }
                out << %(<h3><a href="#{playall.("playlist")}" onclick="return playAudio(href);">PlayAll</a>)
                out << %( (<a href="#{playall.("playlistlow")}" onclick="return playAudio(href);">Low</a>)</h3>)
            end

            mp3s.each_index { |i|
                e = mp3s[i]
                f = (bp+ap+[e]).join("/")
                p = f.to_http
                check = checkbox(hostpath+"/#{e}", p, invitee, "entry") if invitee
                out << %(#{check}<a href="#{signed_href(f)}" onclick="return playAudio(href);">#{e.to_html}</a>)
                out << %( -- (<a href="#{signed_href(f, "playlistlow")}" onclick="return playAudio(href);">low</a>))
                out << %( (<a href="#{signed_href(f, "raw")}">raw</a>))
                out << %(<br>)
            }

            out << %(<table style="font-size:100%;">)
            txts.each { |e|
                p = (bp+ap+[e]).join("/").to_http
                size = File.size(hostpath+"/"+e)
                sizeh = size.to_s
                ["K", "M", "G"].each { |u|
                    break if size < 1000
                    sizeh = sprintf("%.1f%s", size.to_f/1024, u)
                    size /= 1024
                }
                check = checkbox(hostpath+"/#{e}", p, invitee, "entry") if invitee
                out << "<tr>"
                out << %(<td align="right" style="padding-right:10px;">#{sizeh}</td><td>)
                out << %(#{check}<a href="/#{p}">#{e.to_html}</a>)
                out << %( (<a href="/#{p}?o=text">text</a>))
                out << %( (<a href="/#{p}?o=raw">raw</a>))
                out << %(</td>)
                out << "</tr>"
            }
            out << %(</table>)

            out << %(<table style="font-size:100%;">)
            etc.each { |e|
                p = (bp+ap+[e]).join("/").to_http
                size = File.size(hostpath+"/"+e)
                sizeh = size.to_s
                ["K", "M", "G"].each { |u|
                    break if size < 1000
                    sizeh = sprintf("%.1f%s", size.to_f/1024, u)
                    size /= 1024
                }
                check = checkbox(hostpath+"/#{e}", p, invitee, "entry") if invitee
                out << "<tr>"
                if e =~ /\.(mp4|avi|mkv)$/i
                    out << %(<td align="right" style="padding-right:10px;">#{sizeh}</td><td>#{check}<a href="#{signed_href((bp+ap+[e]).join("/"))}">#{e.to_html}</a></td>)
                else
                    out << %(<td align="right" style="padding-right:10px;">#{sizeh}</td><td>#{check}<a href="/#{p}">#{e.to_html}</a></td>)
                end
                out << "</tr>"
            }
            out << %(</table>)
            out << %(<br/>)*2
            out << accessScript(invitee) if invitee
            out << "</body></html>"

            ctx.reply 200,
                "Cache-Control: no-cache",
                "Pragma: no-cache",
                "Connection: close",
                "Content-Type: text/html"
            ctx.io.puts out.string
        when "thumbnail"
            raise WebApp::NotFound, "Invalid thumbnail path" unless File.file?(hostpath)
            cachedir = File.dirname(hostpath)+"/#{DATA}"
            thumbdir = cachedir+"/thumb"
            thumbfile = thumbdir+"/#{ap.last}"

            unless File.file?(thumbfile)
                FileUtils.mkdir_p(thumbdir)
                # one convert at a time per directory
                open(cachedir+"/lock", "w") { |f|
                    f.flock(File::LOCK_EX)
                    # another request may have made it while we waited
                    unless File.file?(thumbfile)
                        # write aside and rename, so nobody serves a half-written
                        # file (keeps the extension: convert picks the format by it)
                        tmp = "#{thumbdir}/.tmp-#{ap.last}"
                        if system("convert", "-resize", "128x128", hostpath, tmp)
                            File.rename(tmp, thumbfile)
                        else
                            File.unlink(tmp) rescue nil
                        end
                    end
                }
            end

            WebApp::File.new(thumbfile, "image/jpeg").call ctx
        when "browsepodcast"
            out = StringIO.new
            out << "<!DOCTYPE html><html><head><meta http-equiv='content-type' content='text/html; charset=UTF-8' /><title>"
            out << ap.join(" / ").to_html
            out << %(</title></head><body style="font-size:150%;">)

            to = access_query(invitee)
            out2 = []
            out2 << %(<a href="/#{bp.join("/").to_http}#{to}">HOME</a>)
            ap.each_index { |i|
                out2 << %(<a href="/#{(bp+ap[0..i]).join("/").to_http}#{to}">#{ap[i].to_html}</a>)
            }
            out << %(<h2>#{out2.join(" / ")}</h2>)

            out << audioPlayer

            url = File.read(hostpath).chomp
            REXML::XPath.each(feed(url).root, "//item") { |e|
                l = []
                REXML::XPath.each(e, 'title/text()|enclosure/@url') { |i|
                    l << i.value
                }
                next unless l.size == 2
                out << %(<b>[EPISODE]</b> <a href="#{Rack::Utils.escape_html(l[1])}" onclick="#{
                    'return playAudio(href);' if l[1] =~ /\.mp3$/i
                }">#{l[0].to_html}</a><br>)
            }
            out << "<br/>"*2;
            out << "</body></html>"

            ctx.reply 200,
                "Cache-Control: no-cache",
                "Pragma: no-cache",
                "Connection: close",
                "Content-Type: text/html"
            ctx.io.puts out.string
        when "remote"
            url = File.read(hostpath).chomp
            # guess content-type and stream
            ctx.reply 302, %(Location: #{url})
        else
            raise WebApp::BadRequest, "Unknown operation:#{op}"
        end
    end
end

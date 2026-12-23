require 'stringio'
require 'rack'
require_relative 'util'
require_relative 'signedlink'
require_relative 'settingbox'
require_relative 'thumbnail'

# The pages of MediaBrowser: a folder, and the episodes of a podcast. Made
# for one request.
#
# Files and folders are called by their names from the root of the media
# tree: ["trip", "a.jpg"].
class MediaPage
    SETTINGS_STYLE = <<~CSS
        /* as high for any number of settings: nothing below may move when a
           click adds one */
        #settings { margin-top: 6px; padding: 1px; height: 7em;
                overflow: auto; }
        #settings:empty::before { content: "직접 정한 것이 없습니다"; }
        #settings a { color: inherit; }
        #settings .setting { pointer-events: none; }
    CSS

    # root: of the media tree, on the host; base: the path MediaBrowser is
    # served at, as names; names: what the page is about; invitee: the
    # account whose access (Access) the page shows and changes, if any
    def initialize access, root, base, names, invitee
        @access = access
        @root = root
        @base = base
        @names = names
        @invitee = invitee
        @out = StringIO.new
    end

    # entries: names in the folder, those to list; login: Session's link
    def folder entries, admin, login
        dirs = entries.find_all {|e| File.directory?(host(at(e))) ||
                e =~ /\.(pod|url)$/i }
        images = entries.find_all {|e| e =~ Thumbnail::IMAGE }
        mp3s = entries.find_all {|e| e=~ /\.mp3$/i }
        txts = entries.find_all {|e| e=~ /\.txt$/i }
        etc = entries - dirs - images - mp3s - txts

        @out << "<!DOCTYPE html><html><head><meta http-equiv='content-type' content='text/html; charset=UTF-8' /><meta name='viewport' content='width=device-width, minimum-scale=1.0, maximum-scale=1.0, user-scalable=no'/><title>"
        @out << @names.join(" / ").to_html
        @out << %(</title></head><body style='font-size:150%;'>)

        @out << %(<div style='position:absolute;top:20px;right:20px;float:right;text-align:right;background-color:rgba(255,255,255,0.7);'>)
        if admin
            @out << %([<a href="?#{"invitee=anyone" unless @invitee}">#{@invitee ? "-" : "+"}</a>])
        end
        @out << %(#{login}</div>)

        access_panel if @invitee
        path_links { |names| checkbox(names, "crumb") }
        dir_list dirs
        image_grid images if images.size > 0
        @out << %(<div style="clear:both;"></div>)
        song_list mp3s, admin if mp3s.size > 0
        file_table(txts) { |e|
            p = url(at(e))
            %(<a href="#{p}">#{e.to_html}</a> (<a href="#{p}?o=text">text</a>) (<a href="#{p}?o=raw">raw</a>))
        }
        file_table(etc) { |e|
            # videos for players outside the browser
            p = e =~ /\.(mp4|avi|mkv)$/i ? signed_url(at(e)) : url(at(e))
            %(<a href="#{p}">#{e.to_html}</a>)
        }
        @out << %(<br/>)*2
        access_script if @invitee
        @out << "</body></html>"
        @out.string
    end

    # episodes: [[title, url of its sound], ...]
    def podcast episodes
        @out << "<!DOCTYPE html><html><head><meta http-equiv='content-type' content='text/html; charset=UTF-8' /><title>"
        @out << @names.join(" / ").to_html
        @out << %(</title></head><body style="font-size:150%;">)

        path_links
        audio_player
        episodes.each { |title, sound|
            @out << %(<b>[EPISODE]</b> <a href="#{Rack::Utils.escape_html(sound)}" onclick="#{
                'return playAudio(href);' if sound =~ /\.mp3$/i
                }">#{title.to_html}</a><br>)
        }
        @out << "<br/>"*2
        @out << "</body></html>"
        @out.string
    end

    # Every setting of the invitee, each with a link to the page that has its
    # checkbox
    def settings
        items = @access.settings(@invitee).map { |path, on|
            names = path.delete_prefix(File.expand_path(@root)).split("/") -
                    [""]
            page = File.directory?(path) ? names : names[0..-2]
            %(<div><span class="setting own"><input type="checkbox" disabled#{
                " checked" if on}></span> <a href="#{url(page)}#{to}">#{
                names.empty? ? "HOME" : names.join("/").to_html}</a></div>)
        }
        items.join
    end

    private

    # Something in the folder of this page
    def at entry
        [*@names, entry]
    end

    def host names
        [@root, *names].join("/")
    end

    def url names
        "/#{(@base+names).join("/").to_http}"
    end

    # One that opens without login, for players outside the browser (see
    # signedlink.rb)
    def signed_url names, op=nil
        "#{url(names)}?#{SignedLink.query((@base+names).join("/"), op)}"
    end

    # What a link to a folder needs, to stay with the account that the page
    # is about
    def to
        "?invitee=#{@invitee.to_http}" if @invitee
    end

    # The access of the invitee to a file or folder: access_script shows it,
    # and what follows from it for the boxes below. kind: "crumb" for a
    # folder in the page's path, "entry" for what is listed.
    def checkbox names, kind
        return unless @invitee
        %(<label class="setting #{kind}" data-own="#{
            @access.own(@invitee, host(names))}" data-url="#{url(names)
            }"><input type="checkbox"></label> )
    end

    def access_panel
        @out << "<style>#{SettingBox::STYLE}#{SETTINGS_STYLE}</style>"
        @out << "<div style='background-color:orange;padding:10px;'>"
        @out << %{Access control for <b>#{@invitee.to_html}</b>.<br/>(change to: <input type='text' name='invitee' onchange='window.location.replace("?invitee="+value);'></input> }
        (@access.accounts - [@invitee]).each { |e|
            @out << %(<a href="?invitee=#{e.to_http}">#{e.to_html}</a> )
        }
        @out << %{)<div id="settings">#{settings}</div></div>}
    end

    # HOME and each folder down to this one, after what the block gives for it
    def path_links
        links = [%(<a href="#{url([])}#{to}">HOME</a>)]
        @names.each_index { |i|
            names = @names[0..i]
            links << %(#{yield names if block_given?}<a href="#{url(names)}#{to}">#{@names[i].to_html}</a>)
        }
        @out << %(<h2>#{links.join(" / ")}</h2>)
    end

    def dir_list dirs
        dirs.each { |e|
            next if e =~ /^\./
            @out << %(<b>[DIR]</b> #{checkbox(at(e), "entry")}<a href="#{url(at(e))}#{to}">#{e.to_html}</a><br>)
        }
    end

    def image_grid images
        @out << %{
            <script type="text/javascript">
                imagePaths = [ #{images.map{|e|url(at(e)).inspect}.join(", ")} ];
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
            }.htrim
        images.each_index { |i|
            e = images[i]
            p = url(at(e))
            abr = e[0...-4]
            if abr.length > 12
                abr[12..-1] = ""
            end
            #out << %(<div style="position:relative;float:left;height:130px;overflow:hidden;" title="#{e.to_html}"><a href="?p=#{p}">)
            if @invitee
                space = %(<span style="display:inline-block;width:22px;"></span> )
            end
            @out << %{
                    <div style="position:relative;float:left;height:130px;overflow:hidden;" title="#{e.to_html}">
                        <a onclick="showImage(#{i});">
                            <image style="padding:1px;" src="#{p}?o=thumbnail"></image>
                        </a>
                        <div style="color:black;font-size:12px;position:absolute;top:3px;left:3px;">#{space}#{abr.to_html}</div>
                        <div style="font-size:12px;position:absolute;top:2px;left:2px;">#{checkbox(at(e), "entry")}<a href="#{p}" style="color:white;text-decoration:none">#{abr.to_html}</a></div>
                    </div>
                }.htrim
        }
    end

    def song_list mp3s, admin
        audio_player
        if mp3s.size > 1
            # a signed link plays the whole folder to whoever has it, so
            # only an admin gets one
            playall = ->(o) {
                admin ? signed_url(@names, o) : "#{url(@names)}?o=#{o}"
            }
            @out << %(<h3><a href="#{playall.("playlist")}" onclick="return playAudio(href);">PlayAll</a>)
            @out << %( (<a href="#{playall.("playlistlow")}" onclick="return playAudio(href);">Low</a>)</h3>)
        end

        mp3s.each { |e|
            @out << %(#{checkbox(at(e), "entry")}<a href="#{signed_url(at(e))}" onclick="return playAudio(href);">#{e.to_html}</a>)
            @out << %( -- (<a href="#{signed_url(at(e), "playlistlow")}" onclick="return playAudio(href);">low</a>))
            @out << %( (<a href="#{signed_url(at(e), "raw")}">raw</a>))
            @out << %(<br>)
        }
    end

    # The size of each file, and the links that the block gives for it
    def file_table files
        @out << %(<table style="font-size:100%;">)
        files.each { |e|
            @out << "<tr>"
            @out << %(<td align="right" style="padding-right:10px;">#{size(e)}</td><td>#{checkbox(at(e), "entry")}#{yield e}</td>)
            @out << "</tr>"
        }
        @out << %(</table>)
    end

    # Of a file in the folder, to read: "812", "1.4M"
    def size entry
        size = File.size(host(at(entry)))
        sizeh = size.to_s
        ["K", "M", "G"].each { |u|
            break if size < 1000
            sizeh = sprintf("%.1f%s", size.to_f/1024, u)
            size /= 1024
        }
        sizeh
    end

    def audio_player
        @out << %{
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

    def access_script
        @out << %{<script type="text/javascript">
            #{SettingBox::SCRIPT}
            const rootOn = #{@access.on?(@invitee, @root)};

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
                        "?o=ac&invitee=#{@invitee}&m=" + m, {method: "POST"});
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
end

# Sends the golden request list to a running server and writes one
# normalized response file per request.
#
#   Capture.run("http://127.0.0.1:19080", outdir)
#
# Only headers the application controls are kept. Bodies of 5xx responses
# are dropped because they carry backtraces, and binary bodies are reduced
# to size + sha256.
require 'net/http'
require 'digest'
require 'fileutils'
require 'json'
require_relative 'fixtures'

module Capture
    ADMIN = "testuser=#{Fixtures::ADMIN}"
    GUEST = "testuser=#{Fixtures::GUEST}"
    TO_GUEST = "invitee=#{Fixtures::GUEST}"
    ORIGIN = "https://ciecet.net"
    KEEP_HEADERS = %w(content-type location set-cookie content-range
                      cache-control accept-ranges last-modified
                      www-authenticate)
    PAIR = {name: "test frame", width: 20, height: 20, format: "jpeg"}

    # [name, method, path, {cookie:, range:, ims:, body:, save_sid:, use_sid:, omit_body:, save_links:,
    #                       json:, bearer:, origin:, save_json:}]
    # path may be a lambda (links, sid) -> path, using links saved from an
    # earlier page (save_links: {name => /href="(...)"/}) or the saved sid.
    # json is a body to send as JSON, or a lambda (links) -> body.
    # save_json: {name => [keys...]} saves a value of a JSON answer into
    # links, and bearer: name sends it as a token (a String is sent as is).
    REQUESTS = [
        # browsing and access control (read-only)
        ["media-root-admin",  "GET", "/media/", cookie: ADMIN, save_links: {
            video: %r{href="(/media/video\.mp4\?[^"]*)"},
            song_raw: %r{href="(/media/song1\.mp3\?o=raw&[^"]*)"} }],
        ["media-sub-admin",   "GET", "/media/sub", cookie: ADMIN],
        ["media-root-guest",  "GET", "/media/", cookie: GUEST],
        ["media-root-anon",   "GET", "/media/"],
        ["private-denied",    "GET", "/media/private/secret.txt", cookie: GUEST],
        ["nested-guest",      "GET", "/media/sub/nested.txt?o=text", cookie: GUEST],
        ["data-dir-hidden",   "GET", "/media/.webapp/access/guest@example.com/sub", cookie: ADMIN],

        # text files
        ["textpager-html",    "GET", "/media/hello%20world.txt", cookie: ADMIN],
        ["textpager-page2",   "GET", "/media/big.txt?p=2", cookie: ADMIN],
        ["textpager-p99",     "GET", "/media/big.txt?p=99", cookie: ADMIN],
        ["text-tricky",       "GET", "/media/a%26b%27s%20%3Cx%3E.txt?o=text", cookie: ADMIN],
        ["raw",               "GET", "/media/hello%20world.txt?o=raw", cookie: ADMIN],
        ["textpager-cp949",   "GET", "/media/sub/deeper/cp949.txt?p=2", cookie: ADMIN],
        ["text-korean",       "GET", "/media/%ED%95%9C%EA%B8%80%20%ED%8C%8C%EC%9D%BC.txt?o=text", cookie: ADMIN],

        # static files, ranges, media
        ["static-mp4",        "GET", "/media/video.mp4", cookie: ADMIN],
        ["range-mp4",         "GET", "/media/video.mp4", cookie: ADMIN, range: "bytes=10-19"],
        ["range-open",        "GET", "/media/video.mp4", cookie: ADMIN, range: "bytes=90-"],
        ["range-suffix",      "GET", "/media/video.mp4", cookie: ADMIN, range: "bytes=-10"],
        ["range-clamped",     "GET", "/media/video.mp4", cookie: ADMIN, range: "bytes=95-200"],
        ["range-beyond",      "GET", "/media/video.mp4", cookie: ADMIN, range: "bytes=200-300"],
        ["range-multi",       "GET", "/media/video.mp4", cookie: ADMIN, range: "bytes=0-1,5-6"],
        ["static-mp3",        "GET", "/media/song1.mp3", cookie: ADMIN],
        ["thumbnail",         "GET", "/media/photo.jpg?o=thumbnail", cookie: ADMIN],
        ["thumbnail-unchanged", "GET", "/media/photo.jpg?o=thumbnail", cookie: ADMIN, ims: "Fri, 01 Jan 2100 00:00:00 GMT"],
        ["static-changed",    "GET", "/media/video.mp4", cookie: ADMIN, ims: "Sat, 01 Jan 2000 00:00:00 GMT"],
        ["static-jpg",        "GET", "/media/photo.jpg", cookie: ADMIN],
        ["static-guessed",    "GET", "/media/private/no%20extension", cookie: ADMIN],
        ["url-redirect",      "GET", "/media/link.url", cookie: ADMIN],
        ["podcast",           "GET", "/media/feed.pod", cookie: ADMIN],
        ["podcast-down",      "GET", "/media/private/down.pod", cookie: ADMIN],
        ["podcast-text",      "GET", "/media/private/text.pod", cookie: ADMIN],
        ["podcast-page",      "GET", "/media/private/page.pod", cookie: ADMIN],
        ["playlist",          "GET", "/media/?o=playlist", cookie: ADMIN],
        ["playlist-anon",     "GET", "/media/?o=playlist"],

        # signed links (no cookie), and tampered ones
        ["signed-video",      "GET", ->(l, _) { l[:video] }],
        ["signed-video-range", "GET", ->(l, _) { l[:video] }, range: "bytes=10-19"],
        ["signed-mp3-raw",    "GET", ->(l, _) { l[:song_raw] }],
        ["signed-other-op",   "GET", ->(l, _) { l[:video] + "&o=raw" }],
        ["signed-other-file", "GET", ->(l, _) { l[:video].sub("video.mp4", "photo.jpg") }],
        ["signed-later-exp",  "GET", ->(l, _) { l[:video].sub(/exp=(\d+)/) { "exp=#{$1.to_i + 3600}" } }],
        ["signed-for-doc",    "GET", ->(l, _) { l[:video].sub("/media/video.mp4", "/doc/nested.txt") }],

        # errors
        ["not-found",         "GET", "/media/nope.txt", cookie: ADMIN],
        ["unknown-op",        "GET", "/media/hello%20world.txt?o=bogus", cookie: ADMIN],
        ["no-app",            "GET", "/nowhere"],

        # WebApp::Dir
        ["files-root",        "GET", "/files/"],
        ["files-sub",         "GET", "/files/sub"],
        ["files-file",        "GET", "/files/hello%20world.txt"],

        # Session redirect flow, up to the Google hand-off
        ["session-new",       "GET", "/doc/", save_sid: true],
        ["session-anonymous", "GET", "/doc/", use_sid: true],
        ["session-bad-state", "GET", "/doc/?code=x&state=forged", use_sid: true],
        ["sid-in-query",      "GET", ->(_, sid) { "/doc/?sid=#{sid}" }],

        # request parsing
        ["echo-get",          "GET", "/echo/a/b?x=1&y=%ED%95%9C&z", cookie: "c=d; e=%41"],
        ["echo-post",         "POST", "/echo/p", body: "hello=world&n=1"],
        ["echo-plus",         "GET", "/echo/q?q=a+b&tag=1&tag=2"],
        ["bad-query",         "GET", "/echo/q?bad=%zz"],
        ["dump",              "GET", "/dump/x?q=1", cookie: "c=d", omit_body: true],
        ["cgi-get",           "GET", "/cgi/extra/path?q=1"],
        ["cgi-post",          "POST", "/cgi", body: "a=b"],

        # album (its clock stands still: number 1 only)
        ["album-page",        "GET", "/album", cookie: ADMIN, omit_body: true],
        ["album-current",     "GET", "/album/current", cookie: ADMIN],
        ["album-number",      "GET", "/album/1", cookie: ADMIN],
        ["album-not-kept",    "GET", "/album/2", cookie: ADMIN],
        ["album-photo",       "GET", "/album/1/photo", cookie: ADMIN],
        ["album-photo-small", "GET", "/album/1/photo?width=15", cookie: ADMIN],
        ["album-photo-jpeg",  "GET", "/album/1/photo?width=800&height=400&format=jpeg", cookie: ADMIN],
        ["album-photo-bad",   "GET", "/album/1/photo?format=tiff", cookie: ADMIN],
        ["album-bad-number",  "GET", "/album/01", cookie: ADMIN],
        ["album-anon",        "GET", "/album/current"],

        # choosing photos: off and on again, as the photo picked must stay
        ["config-page",       "GET", "/album/config", cookie: ADMIN, omit_body: true],
        ["config-thumbnail",  "GET", "/album/config/sub/two.png?o=thumbnail", cookie: ADMIN],
        ["config-preview",    "GET", "/album/config/one.jpg?width=15", cookie: ADMIN],
        ["config-cross",      "PATCH", "/album/config", cookie: ADMIN,
            json: {sub: false}],
        ["config-off",        "PATCH", "/album/config", cookie: ADMIN,
            origin: ORIGIN, json: {sub: false}],
        ["config-on",         "PATCH", "/album/config", cookie: ADMIN,
            origin: ORIGIN, json: {sub: true}],
        ["config-unknown",    "PATCH", "/album/config", cookie: ADMIN,
            origin: ORIGIN, json: {".webapp" => false}],
        ["config-anon",       "GET", "/album/config"],

        # pairing: a device waits, is allowed, renamed, fetches, is revoked
        ["pair-start",        "POST", "/album/pair", json: PAIR,
            save_json: {token: ["token"], code: ["code"]}],
        ["pair-waiting",      "GET", "/album/current", bearer: :token],
        ["pair-list",         "GET", "/album/devices", cookie: ADMIN],
        ["pair-allow-cross",  "POST", ->(l, _) { "/album/devices/#{l[:code]}/allow" },
            cookie: ADMIN],
        ["pair-allow",        "POST", ->(l, _) { "/album/devices/#{l[:code]}/allow" },
            cookie: ADMIN, origin: ORIGIN, save_json: {id: ["mine", 0, "id"]}],
        ["pair-rename",       "PUT", ->(l, _) { "/album/devices/#{l[:id]}/name" },
            cookie: ADMIN, origin: ORIGIN, json: {name: "거실 액자"}],
        ["device-current",    "GET", "/album/current", bearer: :token],
        ["device-photo",      "GET", "/album/1/photo", bearer: :token],
        ["device-devices",    "GET", "/album/devices", bearer: :token],
        ["pair-revoke",       "DELETE", ->(l, _) { "/album/devices/#{l[:id]}" },
            cookie: ADMIN, origin: ORIGIN],
        ["device-revoked",    "GET", "/album/current", bearer: :token],
        ["pair-again",        "POST", "/album/pair", json: {name: "second"},
            save_json: {token: ["token"]}],
        ["pair-unpair",       "DELETE", "/album/pair", bearer: :token],
        ["device-unpaired",   "GET", "/album/current", bearer: :token],
        ["device-unknown",    "GET", "/album/current", bearer: "nonsense"],
        ["pair-bad",          "POST", "/album/pair", json: {name: ""}],
        ["pair-page",         "GET", "/album/pair", omit_body: true],
        ["pair-browser",      "POST", "/album/pair", origin: ORIGIN,
            json: {name: "test browser", cookie: true}],

        # access-control changes (these mutate the fixture tree)
        ["invitee-page",      "GET", "/media/?#{TO_GUEST}", cookie: ADMIN],
        ["ac-by-link",        "GET", "/media/private/secret.txt?o=ac&m=on&#{TO_GUEST}", cookie: ADMIN],
        ["ac-cross",          "POST", "/media/private?o=ac&m=on&#{TO_GUEST}", cookie: ADMIN,
            origin: "https://example.com"],
        ["ac-guest",          "POST", "/media/private?o=ac&m=on", cookie: GUEST,
            origin: ORIGIN],
        ["ac-old-cookie",     "POST", "/media/private?o=ac&m=on",
            cookie: "#{ADMIN}; #{TO_GUEST}", origin: ORIGIN],
        ["ac-bad",            "POST", "/media/private?o=ac&m=r&#{TO_GUEST}", cookie: ADMIN,
            origin: ORIGIN],
        ["ac-gone",           "POST", "/media/private/none?o=ac&m=on&#{TO_GUEST}", cookie: ADMIN,
            origin: ORIGIN],
        ["private-still-denied", "GET", "/media/private/secret.txt?o=text", cookie: GUEST],
        ["ac-grant",          "POST", "/media/private/secret.txt?o=ac&m=on&#{TO_GUEST}", cookie: ADMIN,
            origin: ORIGIN],
        ["private-granted",   "GET", "/media/private/secret.txt?o=text", cookie: GUEST],
        ["private-on-the-way", "GET", "/media/private", cookie: GUEST],
        ["ac-revoke",         "POST", "/media/private/secret.txt?o=ac&m=follow&#{TO_GUEST}", cookie: ADMIN,
            origin: ORIGIN],
        ["ac-revoke-again",   "POST", "/media/private/secret.txt?o=ac&m=follow&#{TO_GUEST}", cookie: ADMIN,
            origin: ORIGIN],
        ["private-revoked",   "GET", "/media/private/secret.txt?o=text", cookie: GUEST],
        ["private-hidden",    "GET", "/media/private", cookie: GUEST],
        ["invitee-newline",   "GET", "/media/sub?invitee=a@b.c%0ax", cookie: ADMIN],
        ["invitee-punctuated", "GET", "/media/sub?invitee=a-b_c@d-e.com", cookie: ADMIN],
        ["ac-grant-song",     "POST", "/media/song1.mp3?o=ac&m=on&#{TO_GUEST}", cookie: ADMIN,
            origin: ORIGIN],
        ["playlist-guest",    "GET", "/media/?o=playlist", cookie: GUEST],

        # a folder goes for all below it, but for what has its own setting
        ["ac-grant-folder",   "POST", "/media/sub?o=ac&m=on&#{TO_GUEST}", cookie: ADMIN,
            origin: ORIGIN],
        ["ac-deny-below",     "POST", "/media/sub/deeper/deep.txt?o=ac&m=off&#{TO_GUEST}", cookie: ADMIN,
            origin: ORIGIN],
        ["sub-after-grant",   "GET", "/media/sub", cookie: GUEST],
        ["deeper-after-grant", "GET", "/media/sub/deeper", cookie: GUEST],
        ["deeper-access",     "GET", "/media/sub/deeper?#{TO_GUEST}", cookie: ADMIN],

        # the album shows a guest only what they may read
        ["album-guest-none",  "GET", "/album/current", cookie: GUEST],
        ["album-guest-none-page", "GET", "/album", cookie: GUEST],
        ["config-guest-none", "GET", "/album/config", cookie: GUEST],
        ["pair-guest-none",   "GET", "/album/devices", cookie: GUEST],
        ["ac-grant-photo",    "POST", "/media/album/sub?o=ac&m=on&#{TO_GUEST}", cookie: ADMIN,
            origin: ORIGIN],
        ["album-guest",       "GET", "/album/current", cookie: GUEST],
        ["config-guest",      "PATCH", "/album/config", cookie: GUEST,
            origin: ORIGIN, json: {}],
        ["config-guest-photo", "GET", "/album/config/one.jpg?o=thumbnail", cookie: GUEST],
    ]

    module_function

    def run base, outdir
        FileUtils.mkdir_p outdir
        uri = URI(base)
        sid = nil
        links = {}
        Net::HTTP.start(uri.host, uri.port) { |http|
            REQUESTS.each { |(name, method, path, opts)|
                opts ||= {}
                path = path.call(links, sid) if path.respond_to?(:call)
                json = opts[:json]
                json = json.call(links) if json.respond_to?(:call)
                req = Net::HTTPGenericRequest.new(method, !!(opts[:body] || json), true, path)
                req["Host"] = "ciecet.net"
                req["Connection"] = "close"
                cookie = [opts[:cookie], (opts[:use_sid] && sid && "sid=#{sid}")].compact
                req["Cookie"] = cookie.join("; ") unless cookie.empty?
                req["Range"] = opts[:range] if opts[:range]
                req["If-Modified-Since"] = opts[:ims] if opts[:ims]
                req["Origin"] = opts[:origin] if opts[:origin]
                if (bearer = opts[:bearer])
                    req["Authorization"] = "Bearer #{bearer.is_a?(Symbol) ? links[bearer] : bearer}"
                end
                if opts[:body]
                    req["Content-Type"] = "application/x-www-form-urlencoded"
                    req.body = opts[:body]
                end
                if json
                    req["Content-Type"] = "application/json"
                    req.body = JSON.generate(json)
                end
                res = http.request(req)
                (opts[:save_links] || {}).each { |k, re|
                    links[k] = res.body.to_s[re, 1] or raise "#{name}: no link #{k}"
                }
                (opts[:save_json] || {}).each { |k, keys|
                    links[k] = JSON.parse(res.body.to_s).dig(*keys) or raise "#{name}: no #{k}"
                }
                if opts[:save_sid]
                    sid = res.get_fields("set-cookie").to_a.join[/sid=(\w+)/, 1]
                end
                File.write(File.join(outdir, "#{name}.txt"),
                    render(method, path, opts.merge(json: json), res))
            }
        }
    end

    def render method, path, opts, res
        out = +"#{method} #{path}\n"
        out << "range: #{opts[:range]}\n" if opts[:range]
        out << "if-modified-since: #{opts[:ims]}\n" if opts[:ims]
        out << "origin: #{opts[:origin]}\n" if opts[:origin]
        out << "bearer: #{opts[:bearer]}\n" if opts[:bearer]
        out << "json: #{JSON.generate(opts[:json])}\n" if opts[:json]
        out << "status: #{res.code}\n"
        KEEP_HEADERS.each { |h|
            # identical repeats count once: nginx adds its own Accept-Ranges
            # to files it sends for us (X-Accel-Redirect)
            res.get_fields(h).to_a.uniq.each { |v| out << "#{h}: #{v}\n" }
        }
        body = (res.body || "").b
        out << "body-size: #{body.bytesize}\n" unless opts[:omit_body] || res.code.start_with?("5")
        out << "---\n"
        if res.code.start_with?("5")
            out << "(5xx body omitted)\n"
        elsif opts[:omit_body]
            out << "(body omitted)\n"
        elsif text?(res, body)
            out << body.force_encoding("UTF-8")
        else
            out << "sha256: #{Digest::SHA256.hexdigest(body)}\n"
        end
        out.gsub(/sid=\h{40}/, "sid=SID").
            gsub(/state=token=\h{32}/, "state=token=TOKEN").
            gsub(/exp=\d+&sig=\h{64}/, "exp=EXP&sig=SIG").
            gsub(/"remain":\d+/, '"remain":REMAIN').
            gsub(/"token":"\h{64}"/, '"token":"TOKEN"').
            gsub(/album_device=\h{64}/, "album_device=TOKEN").
            gsub(/"(code|id)":"[A-Z0-9]{6}"/, '"\\1":"CODE"').
            gsub(%r{/devices/[A-Z0-9]{6}\b}, "/devices/CODE").
            gsub(/"last":\d+/, '"last":LAST').
            gsub(/^last-modified: .*$/, "last-modified: <date>")
    end

    def text? res, body
        type = res["content-type"].to_s
        return false if type =~ %r{^(audio|video|image)/}
        body.dup.force_encoding("UTF-8").valid_encoding?
    end
end

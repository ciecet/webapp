# Builds a throwaway media tree for the golden tests.
#
#   Fixtures.build(dir)  -> creates dir/media (+ dir/feed.xml for the podcast)
#
# Every run starts from a fresh tree because some requests (thumbnails,
# access-control changes) write into it.
require 'fileutils'

module Fixtures
    ADMIN = "admin@example.com"
    GUEST = "guest@example.com"

    module_function

    def build dir
        media = File.join(dir, "media")
        FileUtils.mkdir_p media

        w = ->(rel, data) {
            path = File.join(media, rel)
            FileUtils.mkdir_p File.dirname(path)
            File.binwrite(path, data)
        }

        w.("hello world.txt", "Hello, world.\nSecond line.\n")
        w.("a&b's <x>.txt", "tricky name\n")
        w.("한글 파일.txt", "한글 내용입니다.\n")
        w.(".hidden.txt", "dotfile\n")
        w.("big.txt", (1..400).map { |i| "line #{i}: 가나다라 abcdefghij\n" }.join)
        w.("video.mp4", "0123456789" * 10)
        w.("link.url", "https://example.com/stream\n")
        w.("feed.pod", "file://#{File.join(dir, "feed.xml")}\n")
        w.("sub/nested.txt", "nested\n")
        w.("sub/deeper/deep.txt", "deep\n")
        w.("sub/not utf-8 \xb0\xa1.mp3".b, "left out everywhere\n")
        w.("sub/deeper/cp949.txt", (1..300).map { |i| "#{i}: 가나다라 한글 문장 <&>\n" }.join.encode("CP949"))
        w.("private/secret.txt", "secret\n")
        w.("private/no extension", "%PDF-1.4\n")
        w.("private/down.pod", "file://#{File.join(dir, "no such feed.xml")}\n")
        w.("private/text.pod", "file://#{File.join(media, "big.txt")}\n")
        w.("private/page.pod", "file://#{File.join(dir, "page.html")}\n")
        File.write(File.join(dir, "page.html"),
                "<html><body>Out of order</body></html>")
        FileUtils.mkdir_p File.join(media, ".hidden_dir")

        sh "magick", "-size", "40x30", "xc:red", File.join(media, "photo.jpg")
        sh "magick", "-size", "20x20", "xc:blue", File.join(media, "pic two.png")
        2.times { |i| mp3 File.join(media, "song#{i + 1}.mp3") }

        # access control: <dir>/.webapp/access/<user>
        w.(".webapp/access/#{GUEST}", '{"hello world.txt": true}')
        w.(".webapp/access/anyone", '{"link.url": true}')
        w.("sub/.webapp/access/#{GUEST}", '{"nested.txt": true}')

        File.write(File.join(dir, "feed.xml"), <<~XML)
            <?xml version="1.0" encoding="UTF-8"?>
            <rss version="2.0"><channel><title>Test feed</title>
              <item><title>Episode 1</title>
                <enclosure url="https://example.com/ep1.mp3" type="audio/mpeg"/></item>
              <item><title>Episode &lt;2&gt; &amp; more</title>
                <enclosure url="https://example.com/ep2.mp3?a=1&amp;b=&quot;x&quot;" type="audio/mpeg"/></item>
              <item><title>No enclosure</title></item>
            </channel></rss>
        XML

        # photos for /album, inside the media tree like the real ones; the
        # thumbnail must never be picked
        album = File.join(media, "album")
        img = ->(rel, size, color) {
            path = File.join(album, rel)
            FileUtils.mkdir_p File.dirname(path)

            # a PNG would carry its creation time, and differ every run
            sh "magick", "-size", size, "xc:#{color}",
                    "-define", "png:exclude-chunks=date,time", path
        }
        img.("one.jpg", "40x30", "green")
        img.("sub/two.png", "30x40", "yellow")
        img.("sub/.webapp/thumb/two.png", "8x8", "black")
        File.write(File.join(album, "notes.txt"), "not a photo\n")

        media
    end

    def sh *cmd
        system(*cmd) or raise "failed: #{cmd.join(" ")}"
    end

    # 0.3s of silence, deterministic
    def mp3 path
        IO.popen(["lame", "--quiet", "-r", "-s", "44.1", "-m", "m",
                  "--bitwidth", "16", "--signed", "--little-endian",
                  "-", path], "wb") { |io| io.write("\0" * 26460) }
        raise "lame failed" unless $?.success?
    end
end

#!/usr/bin/env ruby
# Golden test: serve the test app behind a private nginx, replay the request
# list, and compare the responses with test/golden/.
#
# Run it with tools/test, in the test image: the hashes in test/golden/ are
# of what the lame and ImageMagick there make.
#
#   ruby test/golden.rb [SERVER...]           # compare (exit 1 on difference)
#   ruby test/golden.rb --update SERVER       # rewrite test/golden/ from SERVER
#   ruby test/golden.rb --keep ...            # keep the temp dirs for inspection
#
# SERVER is puma, sendfile (Puma with nginx sending whole files), fastcgi,
# scgi or http (default: all). Every one must produce the same responses.
# The app runs under Rack::Lint.
#
# nginx listens on 127.0.0.1:19080 and forwards to the app on :19000.
require 'tmpdir'
require 'socket'
require 'fileutils'
require_relative 'fixtures'
require_relative 'capture'

module Golden
    TEST = __dir__
    GOLDEN = File.join(TEST, "golden")
    FRONT_PORT = 19080
    APP_PORT = 19000
    SERVERS = %w(puma sendfile fastcgi scgi http)

    module_function

    def main args
        update = args.delete("--update")
        keep = args.delete("--keep")
        servers = args.empty? ? SERVERS : args
        unknown = servers - SERVERS
        raise "unknown server: #{unknown.join(", ")}" unless unknown.empty?
        raise "--update takes exactly one server" if update && servers.size != 1

        servers.map { |server| run(server, update, keep) }.all?
    end

    def run server, update, keep
        tmp = Dir.mktmpdir("webapp-golden-#{server}-")
        pids = []
        begin
            media = Fixtures.build(tmp)
            pids << spawn_app(tmp, media, server)
            pids << spawn_nginx(tmp, server, media)
            wait_port APP_PORT
            wait_port FRONT_PORT
            out = File.join(tmp, "out")
            Capture.run("http://127.0.0.1:#{FRONT_PORT}", out)
            if update
                FileUtils.rm_rf GOLDEN
                FileUtils.cp_r out, GOLDEN
                puts "#{server}: updated #{GOLDEN}"
                true
            else
                same = system("diff", "-ru", GOLDEN, out)
                puts "#{server}: #{same ? "OK" : "DIFFERENT"} (#{Capture::REQUESTS.size} requests)"
                same
            end
        ensure
            pids.each { |pid| Process.kill("TERM", pid) rescue nil; Process.wait(pid) rescue nil }
            log = File.join(tmp, "app.log")
            problems = File.file?(log) ? File.readlines(log).grep(/Lint|Error|error/) : []
            puts "#{server}: app log has #{problems.size} error lines, e.g. #{problems.first.strip}" unless problems.empty?
            if keep
                puts "#{server}: kept #{tmp}"
            else
                FileUtils.rm_rf tmp
            end
        end
    end

    def spawn_app tmp, media, server
        env = { "GOOGLE_CLIENT_ID" => "test-client-id",
                "WEBAPP_STATE_DIR" => File.join(tmp, "state") }
        Process.spawn(env, RbConfig.ruby, File.join(TEST, "serve.rb"), media, server, APP_PORT.to_s,
                      out: File.join(tmp, "app.log"), err: [:child, :out])
    end

    def spawn_nginx tmp, server, media
        upstream = "127.0.0.1:#{APP_PORT}"
        location = case server
        when "fastcgi"
            "include #{TEST}/nginx/fastcgi_params; fastcgi_pass #{upstream};"
        when "scgi"
            "include #{TEST}/nginx/scgi_params; scgi_pass #{upstream};"
        else
            "proxy_pass http://#{upstream}; proxy_set_header Host $host; " \
            "proxy_set_header X-Forwarded-Proto https;" +
            (server == "sendfile" ? " proxy_set_header X-Accel-Mapping #{media}/=/_media/;" : "")
        end

        dir = File.join(tmp, "nginx")
        FileUtils.mkdir_p File.join(dir, "tmp")
        File.write(File.join(dir, "nginx.conf"), <<~CONF)
            daemon off;
            user root;      # the owner of the files here, as in the service
            worker_processes 1;
            pid #{dir}/nginx.pid;
            error_log #{dir}/error.log;
            events { worker_connections 64; }
            http {
                access_log #{dir}/access.log;
                client_body_temp_path #{dir}/tmp/body;
                proxy_temp_path #{dir}/tmp/proxy;
                fastcgi_temp_path #{dir}/tmp/fastcgi;
                uwsgi_temp_path #{dir}/tmp/uwsgi;
                scgi_temp_path #{dir}/tmp/scgi;
                server {
                    listen 127.0.0.1:#{FRONT_PORT};
                    server_name ciecet.net;
                    location / { #{location} }
                    location /_media/ { internal; alias #{media}/; }
                }
            }
        CONF
        Process.spawn("nginx", "-p", dir, "-c", File.join(dir, "nginx.conf"), "-e", File.join(dir, "error.log"),
                      out: File.join(dir, "stdout.log"), err: [:child, :out])
    end

    def wait_port port, timeout = 15
        deadline = Time.now + timeout
        begin
            TCPSocket.new("127.0.0.1", port).close
        rescue SystemCallError
            raise "port #{port} did not open" if Time.now > deadline
            sleep 0.1
            retry
        end
    end
end

exit(Golden.main(ARGV.dup) ? 0 : 1) if $0 == __FILE__

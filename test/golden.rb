#!/usr/bin/env ruby
# Golden test: serve the test app behind a private nginx, replay the request
# list, and compare the responses with test/golden/.
#
#   ruby test/golden.rb            # compare (exit 1 on difference)
#   ruby test/golden.rb --update   # rewrite test/golden/ from this run
#   ruby test/golden.rb --keep     # keep the temp dir for inspection
#
# Needs nginx, convert, lame and mpg123. No root: nginx runs as the
# current user on 127.0.0.1:18080 and talks FastCGI to the app on :19000.
require 'tmpdir'
require 'socket'
require 'fileutils'
require_relative 'fixtures'
require_relative 'capture'

module Golden
    TEST = __dir__
    GOLDEN = File.join(TEST, "golden")
    FRONT_PORT = 18080
    APP_PORT = 19000

    module_function

    def main args
        update = args.delete("--update")
        keep = args.delete("--keep")
        tmp = Dir.mktmpdir("webapp-golden-")
        pids = []
        begin
            media = Fixtures.build(tmp)
            pids << spawn_app(tmp, media)
            pids << spawn_nginx(tmp)
            wait_port APP_PORT
            wait_port FRONT_PORT
            out = File.join(tmp, "out")
            Capture.run("http://127.0.0.1:#{FRONT_PORT}", out)
            if update
                FileUtils.rm_rf GOLDEN
                FileUtils.cp_r out, GOLDEN
                puts "updated #{GOLDEN}"
                true
            else
                system("diff", "-ru", GOLDEN, out).tap { |same|
                    puts(same ? "golden: OK (#{Capture::REQUESTS.size} requests)" : "golden: DIFFERENT")
                }
            end
        ensure
            pids.each { |pid| Process.kill("TERM", pid) rescue nil; Process.wait(pid) rescue nil }
            if keep
                puts "kept #{tmp}"
            else
                FileUtils.rm_rf tmp
            end
        end
    end

    def spawn_app tmp, media
        env = { "GOOGLE_CLIENT_ID" => "test-client-id" }
        Process.spawn(env, RbConfig.ruby, File.join(TEST, "serve.rb"), media, APP_PORT.to_s,
                      out: File.join(tmp, "app.log"), err: [:child, :out])
    end

    def spawn_nginx tmp
        dir = File.join(tmp, "nginx")
        FileUtils.mkdir_p File.join(dir, "tmp")
        File.write(File.join(dir, "nginx.conf"), <<~CONF)
            daemon off;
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
                    location / {
                        include #{TEST}/nginx/fastcgi_params;
                        fastcgi_pass localhost:#{APP_PORT};
                    }
                }
            }
        CONF
        Process.spawn("nginx", "-p", dir, "-c", File.join(dir, "nginx.conf"), "-e", File.join(dir, "error.log"),
                      out: File.join(dir, "stdout.log"), err: [:child, :out])
    end

    def wait_port port, timeout = 10
        deadline = Time.now + timeout
        begin
            TCPSocket.new("localhost", port).close
        rescue SystemCallError
            raise "port #{port} did not open" if Time.now > deadline
            sleep 0.1
            retry
        end
    end
end

exit(Golden.main(ARGV.dup) ? 0 : 1) if $0 == __FILE__

class WebHook
    def call ctx
        ctx.reply 200, "Content-Type: plain/text"
        ctx.io.puts %{ok}
        puts 'webhook'

        key = ctx.vars["APP_PATH"][-1]
        p key
        Thread.start(key) { |k|
            p k
            case k
            when "power"
                system("./send KEY_POWER")
            when "volu", "volu"
                5.times {
                    system("./send KEY_VOLUMEUP")
                    sleep 0.8
                }
            when "vold"
                5.times {
                    system("./send KEY_VOLUMEDOWN")
                    sleep 0.8
                }
            end
        }
    end
end

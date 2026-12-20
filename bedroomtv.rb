# Alexa skill endpoint: bedroom TV remote (power, volume) via the IR
# blaster reached by ./send (ssh to the Raspberry Pi, see README).
# Not connected; to use it, uncomment its lines in etc/site.rb. The path it
# was served at was never recorded.
require 'json'

class BedroomTv

    def call ctx
        req = JSON.parse(ctx.content)
        p req["request"]

        response = ""
        key = nil

        case req["request"]["type"]
        when "LaunchRequest"
            response = "Which button?"
            @sessionId = req["session"]["sessionId"]
        when "IntentRequest"
            key = req["request"]["intent"]["name"]
        when "SessionEndedRequest"
            @sessionId = nil
        else
            response = "I cannot understand"
        end

        ctx.reply 200, "Content-Type: application/json"
        ctx.io.puts JSON.generate({
            "response": {
                "outputSpeech": {
                    "type": "SSML",
                    "ssml": "<speak>#{response}</speak>"
                },
                "reprompt": {
                    "outputSpeech": {
                        "type": "SSML",
                        "ssml": "<speak>#{response}</speak>"
                    }
                },
                "shouldEndSession": @sessionId.nil?
            },
            "version": "1.0",
            "sessionAttributes": {}
        })

        return unless key

        Thread.start(key) { |k|
            puts k
            case k
            when "Power"
                system("#{__dir__}/send KEY_POWER")
            when "VolumeUp"
                5.times {
                    system("#{__dir__}/send KEY_VOLUMEUP")
                    sleep 0.8
                }
            when "VolumeDown"
                5.times {
                    system("#{__dir__}/send KEY_VOLUMEDOWN")
                    sleep 0.8
                }
            end
        }
    end
end

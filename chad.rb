# Alexa skill endpoint: answers "okay" and sends a message to the device
# at 192.168.13.5:7777 (socat). Served at /chad.
require 'json'

class Chad

    def call ctx
        req = JSON.parse(ctx.content)
        p req["request"]

        ctx.reply 200, "Content-Type: application/json"
        ctx.io.puts JSON.generate({
            "response": {
                "outputSpeech": {
                    "type": "SSML",
                    "ssml": "<speak>okay</speak>"
                },
                "shouldEndSession": true
            },
            "version": "1.0",
            "sessionAttributes": {}
        })

        Thread.start {
            system("echo '밥무라' | socat - TCP:192.168.13.5:7777,connect-timeout=3")
        }
    end
end

class String
    HTML_ESCAPES = {
        '&' => '&amp;',
        '"' => '&quot;',
        "'" => '&apos;',
        '<' => '&lt;',
        '>' => '&gt;',
        ' ' => '&nbsp;',
        "\n" => '<br/>'
    }
    def to_html()
        gsub(/&|"|>|<| |'|\n/) { |t| HTML_ESCAPES[t] }
    end
    def htrim()
        self.gsub(/\s*\n\s*/, " ")
    end

    HTTP_ESCAPE_CHARS = /([#{Regexp.escape(
        (0x0..0x1f).collect{|c| c.chr }.join + "\x7f"+
        " "+
        '<>#%"'+
        '{}|\\^[]`'+
        (0x80..0xff).collect{|c| c.chr }.join+
        '()'+"'"
    )}])/n

    def to_http()
        b.gsub(HTTP_ESCAPE_CHARS) { |c| "%%%02x"%c.ord}
    end
end

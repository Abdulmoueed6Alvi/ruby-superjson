# frozen_string_literal: true

require "strscan"

module SuperJSON
  # JSON text exactly as JavaScript's JSON.stringify / JSON.parse see it.
  module JSONText
    module_function

    ESCAPES = { '"' => '\\"', "\\" => "\\\\", "\b" => "\\b", "\f" => "\\f", "\n" => "\\n", "\r" => "\\r",
                "\t" => "\\t" }.freeze

    # Formats a Float as JavaScript's Number#toString does.
    def js_number(value)
      return "null" if value.nan? || value.infinite?
      return "0" if value.zero?

      sign = value.negative? ? "-" : ""
      mantissa, exp = value.abs.to_s.split("e")
      int_part, frac_part = mantissa.split(".")
      frac_part = "" if frac_part == "0"
      digits = int_part + frac_part.to_s
      point = int_part.length + exp.to_i
      lead = digits[/\A0*/].length
      digits = digits[lead..]
      point -= lead
      digits = digits.sub(/0+\z/, "")
      k = digits.length
      n = point
      body =
        if k <= n && n <= 21
          digits + ("0" * (n - k))
        elsif n.positive? && n <= 21
          "#{digits[0, n]}.#{digits[n..]}"
        elsif n > -6 && n <= 0
          "0.#{'0' * -n}#{digits}"
        else
          e = n - 1
          e_str = e.negative? ? "-#{-e}" : "+#{e}"
          k == 1 ? "#{digits}e#{e_str}" : "#{digits[0]}.#{digits[1..]}e#{e_str}"
        end
      sign + body
    end

    def generate(value)
      out = +""
      write(value, out)
      out
    end

    def write(value, out)
      case value
      when nil, Undefined then out << "null"
      when true then out << "true"
      when false then out << "false"
      when String then write_string(value, out)
      when Symbol then write_string(value.to_s, out)
      when Integer then out << value.to_s
      when Float then out << js_number(value)
      when Array
        out << "["
        value.each_with_index do |item, i|
          out << "," if i.positive?
          write(item, out)
        end
        out << "]"
      when Hash
        out << "{"
        first = true
        value.each do |k, item|
          next if item.is_a?(Undefined)

          out << "," unless first
          first = false
          write_string(k.to_s, out)
          out << ":"
          write(item, out)
        end
        out << "}"
      else
        raise TypeError, "#{value.class} is not JSON serializable"
      end
    end

    # Writes a string as JSON.stringify does. Lone UTF-16 surrogates, which
    # the reader keeps as their three UTF-8-style bytes, become \udxxx.
    def write_string(str, out)
      out << '"'
      s = str.encoding == Encoding::UTF_8 ? str : str.dup.force_encoding(Encoding::UTF_8)
      if s.valid_encoding?
        out << s.gsub(/["\\\x00-\x1f]/) { |c| ESCAPES[c] || format("\\u%04x", c.ord) }
      else
        bytes = s.b
        i = 0
        run = +"".b
        while i < bytes.bytesize
          b = bytes.getbyte(i)
          if b == 0xED && i + 2 < bytes.bytesize && (0xA0..0xBF).cover?(bytes.getbyte(i + 1))
            code = 0xD000 | ((bytes.getbyte(i + 1) & 0x3F) << 6) | (bytes.getbyte(i + 2) & 0x3F)
            out << escape_valid(run) << format("\\u%04x", code)
            run = +"".b
            i += 3
          else
            run << b
            i += 1
          end
        end
        out << escape_valid(run)
      end
      out << '"'
    end

    def escape_valid(bytes)
      text = bytes.force_encoding(Encoding::UTF_8).scrub("\uFFFD")
      text.gsub(/["\\\x00-\x1f]/) { |c| ESCAPES[c] || format("\\u%04x", c.ord) }
    end

    # Reads JSON the way JSON.parse does: integers JavaScript cannot hold
    # exactly become Floats, and lone surrogates survive.
    def parse(text)
      Parser.new(text).parse
    end

    # A small JSON reader (Ruby's json rejects lone surrogates, which
    # JavaScript allows).
    class Parser
      WS = /[ \t\n\r]*/
      NUMBER = /-?(?:0|[1-9]\d*)(\.\d+)?([eE][+-]?\d+)?/
      PLAIN = /[^"\\\x00-\x1f]+/

      def initialize(text)
        @s = StringScanner.new(text.dup.force_encoding(Encoding::UTF_8))
      end

      def parse
        @s.skip(WS)
        value = read_value(0)
        @s.skip(WS)
        fail_at("unexpected data after the value") unless @s.eos?
        value
      end

      private

      def fail_at(message)
        raise ParseError, "invalid JSON at offset #{@s.pos}: #{message}"
      end

      def read_value(depth)
        fail_at("nested too deeply") if depth > 10_000
        case @s.peek(1)
        when "{" then read_object(depth)
        when "[" then read_array(depth)
        when '"' then read_string
        when "t" then literal("true", true)
        when "f" then literal("false", false)
        when "n" then literal("null", nil)
        when "-", "0".."9" then read_number
        else fail_at("unexpected character")
        end
      end

      def literal(word, value)
        fail_at("invalid literal") unless @s.scan(Regexp.new(Regexp.escape(word)))
        value
      end

      def read_number
        text = @s.scan(NUMBER) or fail_at("invalid number")
        if @s[1].nil? && @s[2].nil?
          n = text.to_i
          n.abs <= MAX_SAFE_INTEGER ? n : n.to_f
        elsif @s[2] && @s[2][1..].to_i.abs > 300
          Rational(text).to_f # no "out of range" warning for 1e400
        else
          text.to_f
        end
      end

      def read_object(depth)
        @s.getch
        obj = {}
        @s.skip(WS)
        return obj if @s.skip(/\}/)

        loop do
          @s.skip(WS)
          fail_at("expected a string key") unless @s.peek(1) == '"'
          key = read_string
          @s.skip(WS)
          fail_at("expected ':'") unless @s.skip(/:/)
          @s.skip(WS)
          obj[key] = read_value(depth + 1)
          @s.skip(WS)
          next if @s.skip(/,/)
          return obj if @s.skip(/\}/)

          fail_at("expected ',' or '}'")
        end
      end

      def read_array(depth)
        @s.getch
        arr = []
        @s.skip(WS)
        return arr if @s.skip(/\]/)

        loop do
          @s.skip(WS)
          arr << read_value(depth + 1)
          @s.skip(WS)
          next if @s.skip(/,/)
          return arr if @s.skip(/\]/)

          fail_at("expected ',' or ']'")
        end
      end

      def read_string
        @s.getch
        out = +"".b
        loop do
          if (plain = @s.scan(PLAIN))
            out << plain.b
          end
          c = @s.getch
          fail_at("unterminated string") if c.nil?
          return finish(out) if c == '"'
          fail_at("control character in string") unless c == "\\"

          e = @s.getch
          case e
          when '"', "\\", "/" then out << e
          when "b" then out << "\b"
          when "f" then out << "\f"
          when "n" then out << "\n"
          when "r" then out << "\r"
          when "t" then out << "\t"
          when "u" then read_unicode(out)
          else fail_at("invalid escape")
          end
        end
      end

      def read_unicode(out)
        code = hex4
        if code.between?(0xD800, 0xDBFF) && @s.check(/\\u[dD][c-fC-F]/)
          @s.pos += 2
          low = hex4
          out << [0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)].pack("U").b
        elsif code.between?(0xD800, 0xDFFF)
          out << [0xED, 0x80 | ((code >> 6) & 0x3F), 0x80 | (code & 0x3F)].pack("C*")
        else
          out << [code].pack("U").b
        end
      end

      def hex4
        text = @s.scan(/\h{4}/) or fail_at("invalid \\u escape")
        text.to_i(16)
      end

      def finish(bytes)
        bytes.force_encoding(Encoding::UTF_8)
      end
    end
  end

  # Raised for text that is not JSON.
  class ParseError < StandardError; end
end

# frozen_string_literal: true

module SuperJSON
  MAX_SAFE_INTEGER = (2**53) - 1

  # JavaScript's +undefined+. Use the SuperJSON::UNDEFINED constant; +nil+ stands for +null+.
  class Undefined
    def inspect = "undefined"
    def to_s = "undefined"
    def nil? = false
  end

  UNDEFINED = Undefined.new.freeze

  # An integer that is always sent as a JavaScript +bigint+. Plain Integers
  # beyond JavaScript's safe range (about 9e15) are sent as bigints too.
  # Bigints read from a payload come back as BigInt, so a round trip keeps
  # them; use #to_i for a plain Integer. Arithmetic works and gives Integers.
  class BigInt < Numeric
    attr_reader :value

    def initialize(value)
      super()
      @value = Integer(value)
    end

    def to_i = @value
    alias to_int to_i
    def to_s(*args) = @value.to_s(*args)
    def inspect = "BigInt(#{@value})"
    def hash = [BigInt, @value].hash
    def eql?(other) = other.is_a?(BigInt) && other.value == @value

    def ==(other)
      other = other.value if other.is_a?(BigInt)
      @value == other
    end

    def <=>(other)
      other = other.value if other.is_a?(BigInt)
      @value <=> other
    end

    def coerce(other) = [other, @value]

    %i[+ - * / % ** & | ^ << >> -@ abs].each do |op|
      define_method(op) do |*args|
        args = args.map { |a| a.is_a?(BigInt) ? a.value : a }
        @value.public_send(op, *args)
      end
    end
  end

  # A String that is sent as a JavaScript URL object.
  class URL < String
    def inspect = "#<SuperJSON::URL #{super}>"
  end

  # A JavaScript regular expression: its source and flags.
  class JSRegExp
    attr_reader :source, :flags

    def initialize(source, flags = "")
      @source = source
      @flags = flags
    end

    # Reads a /source/flags literal, as String(regexp) writes it.
    def self.parse(literal)
      last = literal.rindex("/") || 0
      new(literal[1...last].to_s, literal[(last + 1)..].to_s)
    end

    # Writes a Ruby Regexp as JavaScript would: slashes escaped; IGNORECASE
    # becomes i and MULTILINE (dot matches newline) becomes s.
    def self.from_regexp(regexp)
      flags = +""
      flags << "i" if regexp.options & Regexp::IGNORECASE != 0
      flags << "s" if regexp.options & Regexp::MULTILINE != 0
      source = escape_slashes(regexp.source)
      new(source.empty? ? "(?:)" : source, flags)
    end

    def self.escape_slashes(source)
      out = +""
      escaped = false
      in_class = false
      source.each_char do |ch|
        if escaped
          escaped = false
        elsif ch == "\\"
          escaped = true
        elsif ch == "["
          in_class = true
        elsif ch == "]"
          in_class = false
        elsif ch == "/" && !in_class
          out << "\\"
        end
        out << ch
      end
      out
    end

    # Compiles it as a Ruby Regexp (best effort: i and s carry over, the
    # syntax is not translated).
    def to_regexp
      options = 0
      options |= Regexp::IGNORECASE if flags.include?("i")
      options |= Regexp::MULTILINE if flags.include?("s")
      Regexp.new(source == "(?:)" ? "" : source, options)
    end

    def to_s = "/#{source}/#{flags}"
    def inspect = "#<SuperJSON::JSRegExp #{self}>"
    def ==(other) = other.is_a?(JSRegExp) && other.source == source && other.flags == flags
    alias eql? ==
    def hash = [source, flags].hash
  end

  # A JavaScript Error read from a payload. +name+ and +message+ are always
  # set; +cause+ is set when the error had one (#cause? tells), +stack+ when
  # the sender allowed it, and other allowed properties are in #props.
  class JSError < StandardError
    attr_reader :name, :stack, :props

    NO_CAUSE = Object.new.freeze

    def initialize(message = "", name: "Error", cause: NO_CAUSE, stack: UNDEFINED, props: {})
      super(message)
      @name = name
      @has_cause = !cause.equal?(NO_CAUSE)
      @js_cause = @has_cause ? cause : nil
      @stack = stack
      @props = props.dup
    end

    def cause = @js_cause
    def cause? = @has_cause
    def inspect = "#<SuperJSON::JSError #{name}: #{message}>"
  end

  # Gives a Hash key that compares the way JavaScript's Map and Set compare:
  # strings, numbers, booleans, nil, undefined and bigints by value (NaN
  # equals NaN, -0 equals 0); everything else by identity.
  module SameValueZero
    module_function

    def key(value)
      case value
      when String then value.is_a?(URL) ? [:id, value.object_id] : [:s, value]
      when Symbol then [:s, value.to_s]
      when true, false then [:b, value]
      when nil then [:null]
      when Undefined then [:undefined]
      when BigInt then [:big, value.value]
      when Integer
        value.abs <= MAX_SAFE_INTEGER ? [:n, value.to_f] : [:big, value]
      when Float
        return [:nan] if value.nan?

        [:n, value.zero? ? 0.0 : value]
      else
        [:id, value.object_id]
      end
    end

    def normalize(value)
      value.is_a?(Float) && value.zero? ? 0.0 : value
    end
  end

  # An ordered map with JavaScript Map semantics: keys may be any value,
  # including Hashes and Arrays. See SameValueZero for how keys match.
  class JSMap
    include Enumerable

    def initialize(pairs = nil)
      @keys = []
      @values = []
      @index = {}
      pairs&.each { |k, v| self[k] = v }
    end

    def [](key)
      i = @index[SameValueZero.key(key)]
      i && @values[i]
    end

    def fetch(key, *default)
      i = @index[SameValueZero.key(key)]
      return @values[i] if i
      return yield(key) if block_given?
      return default.first unless default.empty?

      raise KeyError, "key not found: #{key.inspect}"
    end

    def []=(key, value)
      key = SameValueZero.normalize(key)
      k = SameValueZero.key(key)
      if (i = @index[k])
        @values[i] = value
      else
        @index[k] = @keys.length
        @keys << key
        @values << value
      end
    end

    def key?(key) = @index.key?(SameValueZero.key(key))
    alias include? key?
    alias has_key? key?

    def delete(key)
      i = @index.delete(SameValueZero.key(key))
      return nil unless i

      @keys.delete_at(i)
      value = @values.delete_at(i)
      @index.transform_values! { |p| p > i ? p - 1 : p }
      value
    end

    def each(&block)
      return enum_for(:each) unless block

      @keys.zip(@values).each(&block)
      self
    end

    def each_pair(&block) = each(&block)
    def keys = @keys.dup
    def values = @values.dup
    def size = @keys.size
    alias length size
    def empty? = @keys.empty?
    def to_h = @keys.zip(@values).to_h
    def entries = @keys.zip(@values)

    def clear
      @keys.clear
      @values.clear
      @index.clear
      self
    end

    def ==(other)
      return false unless other.is_a?(JSMap) || other.is_a?(Hash)
      return false unless other.size == size

      each.all? { |k, v| other.key?(k) && other[k] == v }
    end

    def inspect = "#<SuperJSON::JSMap #{entries.inspect}>"

    # @api private
    def nth_key(n)
      raise IndexError, "index out of bounds" if n > @keys.size

      n < @keys.size ? @keys[n] : UNDEFINED
    end

    # @api private
    def row_value(n) = n < @values.size ? @values[n] : UNDEFINED

    # @api private
    def set_row_value(n, value)
      @values[n] = value
    end

    # @api private
    def replace_key(old_key, new_key)
      pairs = entries.map { |k, v| [k.equal?(old_key) ? new_key : k, v] }
      clear
      pairs.each { |k, v| self[k] = v }
    end
  end

  # An ordered set with JavaScript Set semantics (see JSMap).
  class JSSet
    include Enumerable

    def initialize(items = nil)
      @items = []
      @index = {}
      items&.each { |item| add(item) }
    end

    def add(value)
      value = SameValueZero.normalize(value)
      k = SameValueZero.key(value)
      unless @index.key?(k)
        @index[k] = @items.length
        @items << value
      end
      self
    end
    alias << add

    def include?(value) = @index.key?(SameValueZero.key(value))
    alias member? include?

    def delete(value)
      i = @index.delete(SameValueZero.key(value))
      return self unless i

      @items.delete_at(i)
      @index.transform_values! { |p| p > i ? p - 1 : p }
      self
    end

    def each(&block)
      return enum_for(:each) unless block

      @items.each(&block)
      self
    end

    def size = @items.size
    alias length size
    def empty? = @items.empty?
    def to_a = @items.dup
    def to_set = Set.new(@items)

    def clear
      @items.clear
      @index.clear
      self
    end

    def ==(other)
      return false unless other.is_a?(JSSet) || other.is_a?(Set)
      return false unless other.size == size

      @items.all? { |item| other.include?(item) }
    end

    def inspect = "#<SuperJSON::JSSet #{@items.inspect}>"

    # @api private
    def nth(n)
      raise IndexError, "index out of bounds" if n > @items.size

      n < @items.size ? @items[n] : UNDEFINED
    end

    # @api private
    def replace_at(index, value)
      items = @items.dup
      items << UNDEFINED while items.size <= index
      items[index] = value
      clear
      items.each { |item| add(item) }
    end
  end

  TYPED_ARRAY_KINDS = %w[
    Int8Array Uint8Array Uint8ClampedArray Int16Array Uint16Array Int32Array
    Uint32Array Float32Array Float64Array BigInt64Array BigUint64Array
  ].freeze

  # A JavaScript typed array: its kind (constructor name, such as
  # "Float32Array") and its values (Floats, or BigInts for the BigInt kinds).
  class TypedArray
    attr_reader :kind, :values

    def initialize(kind, values = [])
      raise ArgumentError, "unknown typed array kind: #{kind.inspect}" unless TYPED_ARRAY_KINDS.include?(kind)

      @kind = kind
      @values = values.to_a
    end

    def ==(other) = other.is_a?(TypedArray) && other.kind == kind && other.values == values
    def inspect = "#<SuperJSON::TypedArray #{kind} #{values.inspect}>"
  end
end

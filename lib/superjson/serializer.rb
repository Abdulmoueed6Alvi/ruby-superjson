# frozen_string_literal: true

require "date"
require "set"
require "time"
require "uri"

module SuperJSON
  # A serializer with its own registered classes, symbols and custom types.
  # The module-level methods (SuperJSON.stringify and friends) use a shared
  # default instance.
  class Serializer
    PathNode = Struct.new(:parent, :key)

    # The first visit of a value, which is also the path node of its children.
    class Seen < PathNode
      attr_accessor :more, :done, :value, :annotations, :object
    end

    # An annotation record not yet flattened into {"a.b" => tree} form.
    Pending = Struct.new(:indices, :rest)

    Context = Struct.new(:dedupe, :seen, :order, :annotations)

    CustomTransformer = Struct.new(:name, :applicable, :serialize, :deserialize)

    ISO_RE = /\A(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})\.(\d{3})Z\z/

    attr_reader :allowed_error_props

    # dedupe: true writes a value that appears several times once, with null
    # in its other places (superjson's dedupe option).
    def initialize(dedupe: false)
      @dedupe = dedupe
      @classes = {}.compare_by_identity
      @classes_by_name = {}
      @class_props = {}.compare_by_identity
      @symbols = {}.compare_by_identity
      @symbols_by_name = {}
      @customs = {}
      @allowed_error_props = []
    end

    def dedupe? = @dedupe

    # Sends instances of +klass+ as ["class", identifier] and rebuilds them
    # on the way back. +identifier+ defaults to the class name; with
    # +allow_props+ only those attributes are sent.
    def register_class(klass, identifier = nil, allow_props: nil)
      return if @classes.key?(klass)

      identifier ||= klass.name.to_s.split("::").last
      @classes[klass] = identifier
      @classes_by_name[identifier] = klass
      @class_props[klass] = allow_props.map(&:to_s) if allow_props
    end

    # Sends +value+ (any sentinel object) as ["symbol", identifier]. Its JSON
    # value is value.description when it has one, else null.
    def register_symbol(value, identifier)
      @symbols[value] = identifier
      @symbols_by_name[identifier] = value
    end

    # Adds a rule for values +applicable+ accepts, sent as ["custom", name].
    def register_custom(name, applicable:, serialize:, deserialize:)
      @customs[name] = CustomTransformer.new(name, applicable, serialize, deserialize)
    end

    # Also sends these attributes of exceptions (name and message always go).
    def allow_error_props(*props)
      @allowed_error_props.concat(props.map(&:to_s))
    end

    # Turns +value+ into {"json" => ..., "meta" => ...}.
    def serialize(value)
      ctx = Context.new(@dedupe, {}, [], nil)
      json = walk(value, ctx, nil, nil)
      result = { "json" => json }
      meta = {}
      annotations = to_record(ctx.annotations)
      meta["values"] = annotations unless annotations.nil?
      equalities = equality_annotations(ctx.order.select(&:more))
      meta["referentialEqualities"] = equalities unless equalities.nil?
      unless meta.empty?
        meta["v"] = 1
        result["meta"] = meta
      end
      result
    end

    # Rebuilds the value from a {"json" => ..., "meta" => ...} payload.
    def deserialize(payload, in_place: false)
      plain = payload.key?("json") ? payload["json"] : payload[:json]
      meta = payload.key?("meta") ? payload["meta"] : payload[:meta]
      result = in_place ? plain : deep_copy(plain)
      if meta.is_a?(Hash)
        legacy = (meta["v"] || 0) < 1
        result = apply_values(result, meta["values"], legacy) unless meta["values"].nil?
        unless meta["referentialEqualities"].nil?
          result = apply_equalities(result, meta["referentialEqualities"], legacy)
        end
      end
      result
    end

    # serialize, written as JSON: byte for byte what superjson's stringify writes.
    def stringify(value) = JSONText.generate(serialize(value))

    # Reads a JSON string written by superjson's stringify.
    def parse(text) = deserialize(JSONText.parse(text), in_place: true)

    private

    # ------------------------------------------------------------ serializing

    def identity_key(value)
      case value
      when nil, true, false, Undefined, Symbol then nil
      when URL then [:id, value]
      when String then nil
      when BigInt then [:big, value.value]
      when Integer then value.abs <= MAX_SAFE_INTEGER ? nil : [:big, value]
      when Float then value.nan? ? [:nan] : nil
      else [:id, value]
      end
    end

    def seen_key(identity)
      identity[0] == :id ? [:id, identity[1].object_id] : identity
    end

    def plain_object?(value)
      value.instance_of?(Hash) && value.each_key.all? { |k| k.is_a?(String) || k.is_a?(Symbol) }
    end

    def struct_like?(value)
      value.is_a?(Struct) || (defined?(Data) && value.is_a?(Data))
    end

    def plain_container?(value)
      value.is_a?(Array) || plain_object?(value) || (struct_like?(value) && !registered_class(value))
    end

    def registered_class(value)
      @classes.empty? ? nil : @classes[value.class]
    end

    def deep?(value)
      plain_container?(value) || value.is_a?(Hash) || value.is_a?(JSMap) || value.is_a?(JSSet) ||
        value.is_a?(Set) || value.is_a?(Exception) || !registered_class(value).nil?
    end

    def transform_registered(value)
      if (identifier = registered_class(value))
        return [object_fields(value, @class_props[value.class]), ["class", identifier]]
      end
      if !@symbols.empty? && (identifier = @symbols[value])
        description = value.respond_to?(:description) ? value.description : nil
        return [description, ["symbol", identifier]]
      end
      @customs.each_value do |custom|
        return [custom.serialize.call(value), ["custom", custom.name]] if custom.applicable.call(value)
      end
      nil
    end

    def transform(value)
      registered = transform_registered(value)
      return registered if registered

      case value
      when Undefined then [nil, "undefined"]
      when nil, true, false then nil
      when BigInt then [value.value.to_s, "bigint"]
      when Integer then value.abs <= MAX_SAFE_INTEGER ? nil : [value.to_s, "bigint"]
      when Float
        special = special_float(value)
        special ? [special, "number"] : nil
      when URL then [value.to_s, "URL"]
      when URI::Generic then [value.to_s, "URL"]
      when String, Symbol then nil
      when TypedArray then [typed_array_out(value.kind, value.values), ["typed-array", value.kind]]
      when Time, DateTime, Date then [iso_string(value), "Date"]
      when Exception then [error_to_plain(value), "Error"]
      when JSRegExp then [value.to_s, "regexp"]
      when Regexp then [JSRegExp.from_regexp(value).to_s, "regexp"]
      when JSSet, Set then [value.to_a, "set"]
      when JSMap then [value.entries.map { |k, v| [k, v] }, "map"]
      when Hash then [value.map { |k, v| [k, v] }, "map"]
      end
    end

    def special_float(value)
      return "NaN" if value.nan?
      return (value.positive? ? "Infinity" : "-Infinity") if value.infinite?
      return "-0" if value.zero? && (1.0 / value).negative?

      nil
    end

    def iso_string(value)
      time =
        case value
        when Time then value
        when DateTime then value.to_time
        else Time.utc(value.year, value.month, value.day)
        end.utc
      year = time.year
      ms = format(".%03dZ", time.usec / 1000)
      if year.between?(0, 9999)
        format("%04d", year) + time.strftime("-%m-%dT%H:%M:%S") + ms
      else
        format("%+07d", year) + time.strftime("-%m-%dT%H:%M:%S") + ms
      end
    end

    def typed_array_out(kind, values)
      values.map do |n|
        if kind.start_with?("Big")
          n.is_a?(BigInt) ? n.value.to_s : Integer(n).to_s
        elsif n.is_a?(Float)
          special_float(n) || n
        else
          n
        end
      end
    end

    def error_to_plain(error)
      if error.is_a?(JSError)
        base = { "name" => error.name, "message" => error.message }
        base["cause"] = error.cause if error.cause?
      else
        base = { "name" => error.class.name.to_s.split("::").last, "message" => error.message }
        base["cause"] = error.cause unless error.cause.nil?
      end
      @allowed_error_props.each do |prop|
        base[prop] =
          if error.is_a?(JSError)
            prop == "stack" ? error.stack : error.props.fetch(prop, UNDEFINED)
          elsif error.respond_to?(prop)
            error.public_send(prop)
          else
            UNDEFINED
          end
      end
      base
    end

    def object_fields(value, props = nil)
      fields =
        if struct_like?(value)
          value.to_h.transform_keys(&:to_s)
        else
          value.instance_variables.to_h { |iv| [iv.to_s.delete_prefix("@"), value.instance_variable_get(iv)] }
        end
      props ? props.to_h { |p| [p, fields.fetch(p, UNDEFINED)] } : fields
    end

    def array_index?(key)
      return false unless key.match?(/\A(?:0|[1-9]\d{0,9})\z/)

      key.length < 10 || key.to_i < 4_294_967_295
    end

    def js_key_order(keys)
      indices, rest = keys.partition { |k| array_index?(k) }
      return keys if indices.empty?

      indices.sort_by(&:to_i) + rest
    end

    def materialize(pending, prefix, out)
      pending.indices.each_slice(2) { |k, tree| out[prefix + k] = tree }
      pending.rest.each_slice(2) do |k, tree|
        tree.is_a?(Pending) ? materialize(tree, prefix + k, out) : out[prefix + k] = tree
      end
      out
    end

    def to_record(annotations) = annotations.is_a?(Pending) ? materialize(annotations, "", {}) : annotations

    def to_path(node)
      path = []
      while node
        path << node.key unless node.key.nil?
        node = node.parent
      end
      path.reverse
    end

    def finish(ctx, seen, value, annotations)
      if seen
        seen.done = true
        seen.value = value
        seen.annotations = annotations
      end
      ctx.annotations = annotations
      value
    end

    def leaf(value, ctx, seen)
      result = transform(value)
      return finish(ctx, seen, result[0], [result[1]]) if result
      return finish(ctx, seen, value, nil) if value.nil? || [true, false].include?(value) ||
                                             value.is_a?(String) || value.is_a?(Numeric) || value.is_a?(Symbol)
      return finish(ctx, seen, value.as_json, nil) if value.respond_to?(:as_json)

      raise TypeError, "#{value.class} cannot be serialized"
    end

    def items_of(value)
      case value
      when Array then [value.each_with_index.map { |item, i| [i.to_s, item] }, true]
      when Hash
        by_key = value.to_h { |k, v| [k.to_s, v] }
        [js_key_order(by_key.keys).map { |k| [k, by_key[k]] }, false]
      else
        fields = object_fields(value)
        [js_key_order(fields.keys).map { |k| [k, fields[k]] }, false]
      end
    end

    def walk(value, ctx, parent, key)
      identity = identity_key(value)
      seen = nil
      if identity
        seen = ctx.seen[seen_key(identity)]
        if seen
          (seen.more ||= []) << PathNode.new(parent, key)
          if seen.done
            if ctx.dedupe
              ctx.annotations = nil
              return nil
            end
            ctx.annotations = seen.annotations
            return seen.value
          end
          ctx.annotations = nil
          return deep?(value) ? nil : leaf(value, ctx, seen)
        end
        seen = Seen.new(parent, key)
        seen.object = value
        ctx.seen[seen_key(identity)] = seen
        ctx.order << seen
        parent = seen
      end

      plain = plain_container?(value)
      return leaf(value, ctx, seen) if !plain && !deep?(value)

      parent = PathNode.new(parent, key) if identity.nil? && !key.nil?

      result = plain ? transform_registered(value) : transform(value)
      transformed = result ? result[0] : value
      return finish(ctx, seen, transformed, [result[1]]) unless transformed.is_a?(Array) || transformed.is_a?(Hash) ||
                                                             struct_like?(transformed)

      items, is_array = items_of(transformed)
      out = is_array ? [] : {}
      inner = nil
      items.each do |index, item|
        if Paths::FORBIDDEN.include?(index)
          raise ArgumentError,
                "Detected property #{index}. This is a prototype pollution risk, please remove it from your object."
        end
        walked = walk(item, ctx, parent, index)
        is_array ? out << walked : out[index] = walked
        child = ctx.annotations
        next if child.nil?

        inner ||= Pending.new([], [])
        escaped = Paths.escape_key(index)
        if child.is_a?(Pending)
          inner.rest.push(escaped + ".", child)
        elsif array_index?(escaped)
          inner.indices.push(escaped, child)
        else
          inner.rest.push(escaped, child)
        end
      end

      annotations =
        if inner
          result ? [result[1], materialize(inner, "", {})] : inner
        elsif result
          [result[1]]
        end
      finish(ctx, seen, out, annotations)
    end

    def equality_annotations(identities)
      result = {}
      root = nil
      identities.each do |seen|
        paths = [to_path(seen)] + seen.more.map { |node| to_path(node) }
        next if paths.length <= 1

        paths = paths.each_with_index.sort_by { |p, i| [p.length, i] }.map(&:first) unless @dedupe
        representative, *identical = paths
        if representative.empty?
          root = identical.map { |p| Paths.stringify(p) }
        else
          result[Paths.stringify(representative)] = identical.map { |p| Paths.stringify(p) }
        end
      end
      ordered = js_key_order(result.keys).to_h { |k| [k, result[k]] }
      return(ordered.empty? ? [root] : [root, ordered]) if root

      ordered.empty? ? nil : ordered
    end

    # ------------------------------------------------------------ deserializing

    def deep_copy(value)
      case value
      when Array then value.map { |v| deep_copy(v) }
      when Hash then value.each_with_object({}) { |(k, v), out| out[k] = deep_copy(v) unless k == "__proto__" }
      else value
      end
    end

    def apply_values(plain, annotations, legacy)
      apply = lambda do |node, path, tree, error|
        return node if tree.nil?

        children = tree.is_a?(Array) ? tree[1] : tree
        if children
          parent = nil
          rest = []
          if error.nil?
            begin
              parent, rest = Paths.walk_deep(node, path)
            rescue StandardError => e
              error = e
            end
          end
          children.each { |k, child| apply.call(parent, rest + Paths.parse(k, legacy), child, error) }
        end
        return node unless tree.is_a?(Array)
        raise error if error

        Paths.set(node, path) { |v| untransform(v, tree[0]) }
      end
      apply.call(plain, [], annotations, nil)
    end

    def apply_equalities(plain, annotations, legacy)
      apply = lambda do |identical, path|
        target = Paths.get(plain, Paths.parse(path, legacy))
        identical.each { |other| plain = Paths.set(plain, Paths.parse(other, legacy)) { target } }
      end
      if annotations.is_a?(Array)
        root, other = annotations
        root.each do |path|
          current = plain
          plain = Paths.set(plain, Paths.parse(path, legacy)) { current }
        end
        other&.each { |path, identical| apply.call(identical, path) }
      else
        annotations.each { |path, identical| apply.call(identical, path) }
      end
      plain
    end

    def untransform(value, annotation)
      if annotation.is_a?(Array)
        kind, name = annotation
        case kind
        when "symbol"
          @symbols_by_name.fetch(name) { raise ArgumentError, "Trying to deserialize unknown symbol" }
        when "class"
          klass = @classes_by_name.fetch(name) { raise ArgumentError, "Trying to deserialize unknown class '#{name}'" }
          build_instance(klass, value)
        when "custom"
          custom = @customs.fetch(name) { raise ArgumentError, "Trying to deserialize unknown custom value" }
          custom.deserialize.call(value)
        when "typed-array" then typed_array_in(value, name)
        else raise ArgumentError, "Unknown transformation: #{annotation.inspect}"
        end
      else
        case annotation
        when "undefined" then UNDEFINED
        when "bigint" then BigInt.new(Integer(value.is_a?(Float) ? value.to_i : value))
        when "Date" then parse_date(value)
        when "Error" then plain_to_error(value)
        when "regexp" then JSRegExp.parse(value.to_s)
        when "set" then JSSet.new(value)
        when "map" then JSMap.new(value.map { |pair| [pair[0], pair.fetch(1, UNDEFINED)] })
        when "number" then js_number(value)
        when "URL" then URL.new(value.to_s)
        else raise ArgumentError, "Unknown transformation: #{annotation.inspect}"
        end
      end
    end

    def js_number(value)
      return value if value.is_a?(Numeric)
      return 0 if value.nil?

      text = value.to_s.strip
      case text
      when "" then 0
      when "Infinity", "+Infinity" then Float::INFINITY
      when "-Infinity" then -Float::INFINITY
      when "-0" then -0.0
      else Float(text, exception: false) || Float::NAN
      end
    end

    # new Date(value) for the strings superjson writes; unreadable dates are nil.
    def parse_date(value)
      return Time.at(Rational(value, 1000)).utc if value.is_a?(Numeric) && value.to_f.finite?
      return nil unless value.is_a?(String)

      if (m = ISO_RE.match(value))
        year, month, day, hour, min, sec, ms = m.captures.map(&:to_i)
        return nil unless month.between?(1, 12) && hour <= 23 && min <= 59 && sec <= 59
        return nil if day < 1 || day > Date.new(year, month, -1).day

        return Time.utc(year, month, day, hour, min, Rational(sec * 1000 + ms, 1000))
      end
      text = value.strip
      return Time.utc(text.to_i) if text.match?(/\A\d{4}\z/)
      return Time.utc(*text.split("-").map(&:to_i)) if text.match?(/\A\d{4}-\d{2}(-\d{2})?\z/)

      Time.iso8601(text.match?(/\d\z/) ? "#{text}Z" : text).utc
    rescue ArgumentError, Date::Error
      nil
    end

    def plain_to_error(value)
      props = @allowed_error_props.reject { |p| p == "stack" }.to_h { |p| [p, value.fetch(p, UNDEFINED)] }
      message = value.fetch("message", "")
      args = { name: value.fetch("name", "Error").to_s, stack: value.fetch("stack", UNDEFINED), props: props }
      args[:cause] = value["cause"] if value.key?("cause")
      JSError.new(message.is_a?(Undefined) ? "" : message.to_s, **args)
    end

    def typed_array_in(values, kind)
      raise ArgumentError, "Trying to deserialize unknown typed array" unless TYPED_ARRAY_KINDS.include?(kind)

      converted =
        if kind.start_with?("Big")
          values.map { |v| BigInt.new(Integer(v)) }
        else
          values.map { |v| v.is_a?(String) ? js_number(v) : v }.map { |v| kind.start_with?("Float") ? v.to_f : v }
        end
      TypedArray.new(kind, converted)
    end

    def build_instance(klass, fields)
      if klass < Struct || (defined?(Data) && klass < Data)
        members = klass.members.map(&:to_s)
        args = members.to_h { |m| [m.to_sym, fields[m]] }
        return klass < Struct ? klass.new(**args) : klass.new(**args)
      end
      instance = klass.allocate
      fields.each { |k, v| instance.instance_variable_set(:"@#{k}", v) } if fields.is_a?(Hash)
      instance
    end
  end
end

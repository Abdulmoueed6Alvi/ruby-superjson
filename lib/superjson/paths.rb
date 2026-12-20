# frozen_string_literal: true

module SuperJSON
  # Annotation paths: dotted keys with "\." and "\\" escapes, and deep
  # get / set along them.
  module Paths
    module_function

    FORBIDDEN = %w[__proto__ prototype constructor].freeze

    def escape_key(key)
      return key unless key.include?("\\") || key.include?(".")

      key.gsub("\\", "\\\\\\\\").gsub(".", "\\.")
    end

    def stringify(path) = path.map { |p| escape_key(p.to_s) }.join(".")

    def parse(text, legacy)
      return [""] if text.empty?
      return text.split(".", -1) unless text.include?("\\")

      result = []
      segment = +""
      i = 0
      while i < text.length
        char = text[i]
        nxt = text[i + 1]
        if !legacy && char == "\\"
          if nxt == "\\"
            segment << "\\"
            i += 2
            next
          end
          raise ArgumentError, "invalid path" unless nxt == "."
        end
        if char == "\\" && nxt == "."
          segment << "."
          i += 2
          next
        end
        if char == "."
          result << segment
          segment = +""
        else
          segment << char
        end
        i += 1
      end
      result << segment
    end

    def validate(path)
      FORBIDDEN.each do |key|
        raise ArgumentError, "#{key} is not allowed as a property" if path.include?(key)
      end
    end

    # +key as an array index, or nil when it is not one.
    def js_index(key)
      text = key.to_s.strip
      return 0 if text.empty?

      number = Float(text, exception: false)
      return nil if number.nil? || number.nan? || number.negative? || number != number.floor || number.infinite?

      number.to_i
    end

    def nth_number(key)
      js_index(key) or raise IndexError, "index out of bounds"
    end

    def index_get(list, key)
      i = js_index(key)
      i.nil? || i >= list.length ? UNDEFINED : list[i]
    end

    def key_selector?(selector) = js_index(selector) == 0 # rubocop:disable Style/NumericPredicate

    def hash_get(hash, key) = hash.key?(key) ? hash[key] : UNDEFINED

    def attribute(obj, key)
      if obj.is_a?(JSError)
        case key
        when "name" then return obj.name
        when "message" then return obj.message
        when "cause" then return obj.cause? ? obj.cause : UNDEFINED
        when "stack" then return obj.stack
        end
        return obj.props.fetch(key, UNDEFINED)
      end
      return UNDEFINED unless key.match?(/\A[a-z]\w*\z/i)

      if obj.respond_to?(:to_h) && !obj.is_a?(Array)
        fields = obj.to_h
        return fields[key.to_sym] if fields.key?(key.to_sym)
        return fields[key] if fields.key?(key)
      end
      ivar = :"@#{key}"
      obj.instance_variable_defined?(ivar) ? obj.instance_variable_get(ivar) : UNDEFINED
    end

    def get(obj, path)
      validate(path)
      i = 0
      while i < path.length
        key = path[i]
        obj =
          case obj
          when JSSet then obj.nth(nth_number(key))
          when JSMap
            row = nth_number(key)
            i += 1
            key_selector?(path[i].to_s) ? obj.nth_key(row) : obj.row_value(row)
          when Array then index_get(obj, key)
          when Hash then hash_get(obj, key)
          when nil, Undefined then raise TypeError, "cannot read #{key.inspect} of #{obj.inspect}"
          else attribute(obj, key)
          end
        i += 1
      end
      obj
    end

    def walk(parent, path)
      i = 0
      while i < path.length - 1
        key = path[i]
        case parent
        when JSSet then parent = parent.nth(nth_number(key))
        when JSMap
          return [parent, i] if i == path.length - 2

          row = nth_number(key)
          i += 1
          parent = key_selector?(path[i]) ? parent.nth_key(row) : parent.row_value(row)
        when Array then parent = index_get(parent, key)
        when Hash then parent = hash_get(parent, key)
        end
        i += 1
      end
      [parent, i]
    end

    def walk_deep(obj, path)
      validate(path)
      parent, i = walk(obj, path)
      [parent, path[i..]]
    end

    def set(obj, path)
      validate(path)
      return yield(obj) if path.empty?

      parent, = walk(obj, path)
      last = path[-1]
      case parent
      when Array
        i = js_index(last)
        if i
          parent << UNDEFINED while parent.length <= i
          parent[i] = yield(parent[i])
        end
      when Hash
        parent[last] = yield(hash_get(parent, last))
      when JSSet
        i = nth_number(last)
        old = parent.nth(i)
        new = yield(old)
        parent.replace_at(i, new) unless new.equal?(old)
      when JSMap
        row = nth_number(path[-2])
        key = parent.nth_key(row)
        if key_selector?(last)
          new_key = yield(key)
          parent.replace_key(key, new_key) unless new_key.equal?(key)
        elsif row < parent.size
          parent.set_row_value(row, yield(parent.row_value(row)))
        else
          parent[key] = yield(UNDEFINED)
        end
      end
      obj
    end
  end
end

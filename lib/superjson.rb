# frozen_string_literal: true

require_relative "superjson/version"
require_relative "superjson/types"
require_relative "superjson/json_text"
require_relative "superjson/paths"
require_relative "superjson/serializer"

# Reads and writes superjson payloads
# (https://github.com/flightcontrol-hq/superjson), the JSON format tRPC,
# Next.js and Blitz apps use to send dates, Maps, Sets, bigints, undefined,
# NaN, regular expressions, errors and shared or circular references.
#
#   SuperJSON.stringify({ "at" => Time.utc(2026, 1, 2), "ids" => Set[1, 2] })
#   # => '{"json":{"at":"2026-01-02T00:00:00.000Z","ids":[1,2]},"meta":{"values":{"at":["Date"],"ids":["set"]},"v":1}}'
module SuperJSON
  class << self
    # The shared Serializer the module methods use.
    def default = @default ||= Serializer.new

    attr_writer :default

    def serialize(value) = default.serialize(value)
    def deserialize(payload, in_place: false) = default.deserialize(payload, in_place: in_place)
    def stringify(value) = default.stringify(value)
    def parse(text) = default.parse(text)

    def register_class(klass, identifier = nil, allow_props: nil)
      default.register_class(klass, identifier, allow_props: allow_props)
    end

    def register_symbol(value, identifier) = default.register_symbol(value, identifier)

    def register_custom(name, applicable:, serialize:, deserialize:)
      default.register_custom(name, applicable: applicable, serialize: serialize, deserialize: deserialize)
    end

    def allow_error_props(*props) = default.allow_error_props(*props)
  end
end

# frozen_string_literal: true

require_relative "test_helper"

class SuperJSONTest < Minitest::Test
  S = SuperJSON

  def roundtrip(value, sj = S::Serializer.new) = sj.parse(sj.stringify(value))

  def test_plain_json_has_no_meta
    assert_equal({ "json" => { "a" => 1, "b" => [true, nil, "x"] } }, S.serialize({ a: 1, "b" => [true, nil, "x"] }))
    assert_equal '{"json":[1,2.5,"é"]}', S.stringify([1, 2.5, "é"])
  end

  def test_dates
    time = Time.utc(2026, 12, 20, 6, 30, Rational(15_123_456, 1_000_000))
    text = S.stringify({ "at" => time })
    assert_equal '{"json":{"at":"2026-12-20T06:30:15.123Z"},"meta":{"values":{"at":["Date"]},"v":1}}', text
    back = S.parse(text)["at"]
    assert_equal Time.utc(2026, 12, 20, 6, 30, Rational(15_123, 1000)), back
    assert back.utc?
  end

  def test_dates_in_other_zones_and_date_objects
    assert_equal "2026-01-01T00:00:00.000Z", S.serialize(Time.new(2026, 1, 1, 5, 0, 0, "+05:00"))["json"]
    assert_equal "0999-02-03T00:00:00.000Z", S.serialize(Date.new(999, 2, 3))["json"]
    assert_equal "+020000-01-01T00:00:00.000Z", S.serialize(Time.utc(20_000))["json"]
    assert_nil S.deserialize({ "json" => "not a date", "meta" => { "values" => ["Date"], "v" => 1 } })
    assert_equal Time.utc(2026, 1, 2), S.deserialize({ "json" => "2026-01-02", "meta" => { "values" => ["Date"] } })
  end

  def test_special_numbers
    text = S.stringify([Float::NAN, Float::INFINITY, -Float::INFINITY, -0.0, 0.0, 1e21, 1.0])
    assert_equal '{"json":["NaN","Infinity","-Infinity","-0",0,1e+21,1],' \
                 '"meta":{"values":{"0":["number"],"1":["number"],"2":["number"],"3":["number"]},"v":1}}', text
    back = S.parse(text)
    assert back[0].nan?
    assert_equal Float::INFINITY, back[1]
    assert((1.0 / back[3]).negative?)
  end

  def test_bigints
    text = S.stringify({ "small" => 5, "big" => 2**70, "forced" => S::BigInt.new(5) })
    assert_equal '{"json":{"small":5,"big":"1180591620717411303424","forced":"5"},' \
                 '"meta":{"values":{"big":["bigint"],"forced":["bigint"]},"v":1}}', text
    back = S.parse(text)
    assert_equal 2**70, back["big"]
    assert_kind_of S::BigInt, back["big"]
    assert_equal 2**70 + 1, back["big"] + 1
    assert_equal 5, back["small"]
  end

  def test_unsafe_json_integers_read_as_floats
    back = S.parse('{"json":1152921504606847000}')
    assert_kind_of Float, back
    assert_equal '{"json":1152921504606847000}', S.stringify(back)
  end

  def test_undefined
    text = S.stringify({ "a" => S::UNDEFINED, "b" => [S::UNDEFINED] })
    assert_equal '{"json":{"a":null,"b":[null]},"meta":{"values":{"a":["undefined"],"b.0":["undefined"]},"v":1}}', text
    back = S.parse(text)
    assert_same S::UNDEFINED, back["a"]
    assert_equal "undefined", S::UNDEFINED.inspect
  end

  def test_sets_and_maps
    back = roundtrip({ "tags" => Set["b", "a"], "scores" => S::JSMap.new([["x", 1], [2, "two"]]) })
    assert_kind_of S::JSSet, back["tags"]
    assert_equal %w[b a], back["tags"].to_a
    assert_equal 1, back["scores"]["x"]
    assert_equal "two", back["scores"][2]
  end

  def test_hash_with_other_keys_is_a_map
    assert_equal '{"json":[[1,"one"],[[2,3],"pair"]],"meta":{"values":["map"],"v":1}}', S.stringify({ 1 => "one", [2, 3] => "pair" })
  end

  def test_symbol_keys_are_object_keys
    assert_equal '{"json":{"name":"x"}}', S.stringify({ name: "x" })
  end

  def test_map_keys_keep_identity
    key = { "id" => 1 }
    other = { "id" => 1 }
    map = S::JSMap.new([[key, "first"], [other, "second"]])
    assert_equal 2, map.size
    back = roundtrip(map)
    assert_equal [{ "id" => 1 }, { "id" => 1 }], back.keys
    assert_equal "second", back[back.keys[1]]
  end

  def test_js_set_semantics
    set = S::JSSet.new([1, 1.0, "1", true, Float::NAN, Float::NAN, nil, S::UNDEFINED, S::BigInt.new(1)])
    assert_equal 7, set.size
    assert set.include?(Float::NAN)
    set.delete("1")
    refute set.include?("1")
    assert_equal [3, 1, 2], S::JSSet.new([3, 1, 2]).to_a
  end

  def test_js_map_order
    map = S::JSMap.new
    map["b"] = 1
    map["a"] = 2
    map["b"] = 3
    map.delete("a")
    map["c"] = 4
    assert_equal [["b", 3], ["c", 4]], map.entries
    assert_equal({ "b" => 3, "c" => 4 }, map.to_h)
    map[-0.0] = "zero"
    assert_equal "zero", map[0]
  end

  def test_referential_equality
    shared = { "z" => 1 }
    text = S.stringify([shared, { "y" => shared }, shared])
    assert_equal '{"json":[{"z":1},{"y":{"z":1}},{"z":1}],"meta":{"referentialEqualities":{"0":["2","1.y"]},"v":1}}', text
    back = S.parse(text)
    assert_same back[0], back[2]
    assert_same back[0], back[1]["y"]
  end

  def test_cycles_and_dedupe
    node = { "name" => "root" }
    node["self"] = node
    back = roundtrip(node)
    assert_same back, back["self"]
    list = []
    list << list
    assert_equal '{"json":[null],"meta":{"referentialEqualities":[["0"]],"v":1}}', S.stringify(list)
    shared = { "z" => 1 }
    assert_equal '{"json":[{"z":1},null],"meta":{"referentialEqualities":{"0":["1"]},"v":1}}',
                 S::Serializer.new(dedupe: true).stringify([shared, shared])
  end

  def test_key_order_and_escaping
    text = S.stringify({ "b" => 1, "10" => S::UNDEFINED, "2" => 3, "x.y" => S::UNDEFINED, "a\\b" => S::UNDEFINED })
    assert_equal '{"json":{"2":3,"10":null,"b":1,"x.y":null,"a\\\\b":null},' \
                 '"meta":{"values":{"10":["undefined"],"x\\\\.y":["undefined"],"a\\\\\\\\b":["undefined"]},"v":1}}', text
    back = S.parse(text)
    assert_same S::UNDEFINED, back["x.y"]
    assert_same S::UNDEFINED, back["a\\b"]
  end

  def test_regexps
    text = S.stringify([S::JSRegExp.new("a/b", "gi"), %r{x/y}i])
    assert_equal '{"json":["/a/b/gi","/x\\\\/y/i"],"meta":{"values":{"0":["regexp"],"1":["regexp"]},"v":1}}', text
    back = S.parse('{"json":"/a\\\\/b/gi","meta":{"values":["regexp"],"v":1}}')
    assert_equal S::JSRegExp.new("a\\/b", "gi"), back
    assert_match back.to_regexp, "A/B"
  end

  def test_urls
    text = S.stringify(URI("https://example.com/a%20b"))
    assert_equal '{"json":"https://example.com/a%20b","meta":{"values":["URL"],"v":1}}', text
    assert_kind_of S::URL, S.parse(text)
  end

  def test_errors
    error =
      begin
        begin
          raise KeyError, "missing"
        rescue KeyError
          raise ArgumentError, "bad value"
        end
      rescue ArgumentError => e
        e
      end
    text = S.stringify(error)
    assert_equal '{"json":{"name":"ArgumentError","message":"bad value","cause":{"name":"KeyError","message":"missing"}},' \
                 '"meta":{"values":["Error",{"cause":["Error"]}],"v":1}}', text
    back = S.parse(text)
    assert_kind_of S::JSError, back
    assert_equal "ArgumentError", back.name
    assert_equal "bad value", back.message
    assert_equal "KeyError", back.cause.name
    refute S::JSError.new("x").cause?
  end

  class HttpError < StandardError
    attr_reader :code

    def initialize(message, code)
      super(message)
      @code = code
    end
  end

  def test_error_props
    sj = S::Serializer.new
    sj.allow_error_props("code")
    text = sj.stringify(HttpError.new("nope", 404))
    assert_equal '{"json":{"name":"HttpError","message":"nope","code":404},"meta":{"values":["Error"],"v":1}}', text
    back = sj.parse(text)
    assert_equal({ "code" => 404 }, back.props)
    assert_equal text, sj.stringify(back)
  end

  def test_typed_arrays
    text = S.stringify([S::TypedArray.new("Uint8Array", [0, 255]), S::TypedArray.new("Float32Array", [0.5, Float::NAN])])
    assert_equal '{"json":[[0,255],[0.5,"NaN"]],"meta":{"values":{"0":[["typed-array","Uint8Array"]],' \
                 '"1":[["typed-array","Float32Array"]]},"v":1}}', text
    back = S.parse(text)
    assert_equal S::TypedArray.new("Uint8Array", [0, 255]), back[0]
    assert back[1].values[1].nan?
    big = S.parse(S.stringify(S::TypedArray.new("BigInt64Array", [-(2**63)])))
    assert_equal [-(2**63)], big.values.map(&:to_i)
  end

  Point = Struct.new(:x, :y, keyword_init: true)

  class Account
    attr_reader :owner, :secret

    def initialize(owner, secret)
      @owner = owner
      @secret = secret
    end
  end

  def test_registered_classes
    sj = S::Serializer.new
    sj.register_class(Point)
    sj.register_class(Account, "acct", allow_props: [:owner])
    text = sj.stringify([Point.new(x: 1, y: 2), Account.new("me", "hunter2")])
    assert_equal '{"json":[{"x":1,"y":2},{"owner":"me"}],' \
                 '"meta":{"values":{"0":[["class","Point"]],"1":[["class","acct"]]},"v":1}}', text
    back = sj.parse(text)
    assert_equal Point.new(x: 1, y: 2), back[0]
    assert_equal "me", back[1].owner
    assert_nil back[1].secret
    assert_raises(ArgumentError) { S::Serializer.new.parse(text) }
  end

  def test_unregistered_structs_are_plain_objects
    assert_equal({ "json" => { "x" => 3, "y" => 4 } }, S.serialize(Point.new(x: 3, y: 4)))
  end

  def test_custom
    require "bigdecimal"
    sj = S::Serializer.new
    sj.register_custom("decimal.js", applicable: ->(v) { v.is_a?(BigDecimal) },
                                     serialize: ->(v) { v.to_s("F") }, deserialize: ->(v) { BigDecimal(v) })
    text = sj.stringify({ "price" => BigDecimal("10.50") })
    assert_equal '{"json":{"price":"10.5"},"meta":{"values":{"price":[["custom","decimal.js"]]},"v":1}}', text
    assert_equal BigDecimal("10.5"), sj.parse(text)["price"]
  rescue LoadError
    skip "bigdecimal not installed"
  end

  def test_symbols
    marker = Object.new
    def marker.description = "marker"
    sj = S::Serializer.new
    sj.register_symbol(marker, "my-marker")
    text = sj.stringify({ "m" => marker })
    assert_equal '{"json":{"m":"marker"},"meta":{"values":{"m":[["symbol","my-marker"]]},"v":1}}', text
    assert_same marker, sj.parse(text)["m"]
    assert_raises(ArgumentError) { S::Serializer.new.parse(text) }
  end

  def test_prototype_pollution_keys
    assert_raises(ArgumentError) { S.stringify({ "__proto__" => 1 }) }
    assert_raises(ArgumentError) { S.deserialize({ "json" => {}, "meta" => { "values" => { "__proto__.x" => ["undefined"] }, "v" => 1 } }) }
  end

  def test_bad_input
    assert_raises(ArgumentError) { S.deserialize({ "json" => 1, "meta" => { "values" => ["nope"], "v" => 1 } }) }
    assert_raises(S::ParseError) { S.parse("{") }
    assert_raises(TypeError) { S.stringify({ "x" => Object.new }) }
  end

  def test_legacy_paths
    payload = { "json" => { "a.b" => nil }, "meta" => { "values" => { "a\\.b" => ["undefined"] } } }
    assert_same S::UNDEFINED, S.deserialize(payload)["a.b"]
  end

  def test_deserialize_copies_unless_in_place
    payload = { "json" => { "d" => "1970-01-01T00:00:00.000Z" }, "meta" => { "values" => { "d" => ["Date"] }, "v" => 1 } }
    out = S.deserialize(payload)
    assert_kind_of Time, out["d"]
    assert_equal "1970-01-01T00:00:00.000Z", payload["json"]["d"]
    assert_same payload["json"], S.deserialize(payload, in_place: true)
  end

  def test_strings
    text = '{"json":["\\ud800","😀","' + "\u2028" + '","\\u0000"]}'
    assert_equal text, S.stringify(S.parse(text))
  end

  def test_js_number_format
    { 1.0 => "1", 0.1 => "0.1", 1e21 => "1e+21", 1e20 => "100000000000000000000", 1e-7 => "1e-7",
      1e-6 => "0.000001" }.each { |f, want| assert_equal want, S::JSONText.js_number(f) }
  end
end

# frozen_string_literal: true

# Compares this gem with superjson 2.2.7, the JavaScript library it ports, by
# running test/js/compat.mjs with Node.js. Skipped when Node.js or the npm
# package are missing (install with: cd test/js && npm install). Set
# SUPERJSON_REQUIRE_JS=1 to make a missing setup an error, as CI does.

require_relative "test_helper"
require "open3"

class JsCompatTest < Minitest::Test
  JS_DIR = File.expand_path("js", __dir__)
  HAVE_JS = system("node --version", out: File::NULL, err: File::NULL) &&
            File.directory?(File.join(JS_DIR, "node_modules", "superjson"))
  CASES = Integer(ENV.fetch("SUPERJSON_RANDOM_CASES", "400"))

  KEYS = ["a", "b", "x.y", "a\\b", "0", "7", "10", "01", "é", "π.π", "", "\\."].freeze
  STRINGS = ["", "hello", "a.b", "ü", "😀", "line\nbreak", '"q"', "\u2028"].freeze

  def setup
    return if HAVE_JS
    raise "Node.js and test/js/node_modules are required (SUPERJSON_REQUIRE_JS=1)" if ENV["SUPERJSON_REQUIRE_JS"] == "1"

    skip "node or superjson not installed in test/js"
  end

  def run_js(input, *args)
    out, err, status = Open3.capture3("node", "compat.mjs", *args, stdin_data: input, chdir: JS_DIR)
    raise "node failed: #{err}" unless status.success?

    JSON.parse(out)
  end

  def rewrite(text, dedupe)
    sj = SuperJSON::Serializer.new(dedupe: dedupe)
    sj.stringify(sj.parse(text))
  end

  def test_ruby_rewrites_javascript_output_byte_for_byte
    fixtures = run_js("", "fixtures", CASES.to_s)
    expected = run_js(JSON.generate(fixtures), "roundtrip")
    failures = fixtures.zip(expected).filter_map do |c, want|
      got = rewrite(c["text"], c["dedupe"])
      [c["name"], c["text"], want, got] unless got == want
    end
    assert_empty failures.first(3), "#{failures.size} of #{fixtures.size} cases differ"
  end

  def test_handpicked_values_read_as_expected
    by_name = run_js("", "fixtures", "0").to_h { |c| [c["name"], c["text"]] }
    assert_equal Time.utc(2026, 12, 20, 6, 30, Rational(15_123, 1000)), SuperJSON.parse(by_name["date"])
    assert_equal [1, -123_456_789_012_345_678_901_234_567_890, 0], SuperJSON.parse(by_name["bigints"])
    error = SuperJSON.parse(by_name["error"])
    assert_kind_of SuperJSON::JSError, error
    assert_equal "TypeError", error.name
    assert_equal Time.at(0, 5, :millisecond).utc, error.cause
    cyclic = SuperJSON.parse(by_name["cycle"])
    assert_same cyclic, cyclic["self"]
    shared = SuperJSON.parse(by_name["shared"])
    assert_same shared[0], shared[2]
    assert_same shared[0], shared[1]["y"]
    keys = SuperJSON.parse(by_name["keys"])
    assert_equal ["2", "10", "b", "x.y", "a\\b", ""], keys.keys
    assert_same SuperJSON::UNDEFINED, keys["x.y"]
  end

  def random_value(rnd, depth, pool)
    return pool.sample(random: rnd) if !pool.empty? && rnd.rand < 0.08

    if depth <= 0 || rnd.rand < 0.45
      case rnd.rand(14)
      when 0 then rnd.rand(-1000..999)
      when 1 then (rnd.rand - 0.5) * (10.0**rnd.rand(-20..19))
      when 2 then [Float::NAN, Float::INFINITY, -Float::INFINITY, -0.0, 0.0, (2**53) - 1, 1e21, 5e-324].sample(random: rnd)
      when 3 then STRINGS.sample(random: rnd)
      when 4 then SuperJSON::UNDEFINED
      when 5 then nil
      when 6 then rnd.rand < 0.5
      when 7 then [SuperJSON::BigInt.new(rnd.rand(10**6)), (2**64) + rnd.rand(100), -(2**70)].sample(random: rnd)
      when 8 then Time.at(Time.utc(1000).to_r + Rational(rnd.rand(2 * (10**14)), 1000)).utc
      when 9 then [SuperJSON::JSRegExp.new("a.b", "g"), SuperJSON::JSRegExp.new("x\\/y", "i")].sample(random: rnd)
      when 10 then SuperJSON::URL.new(["https://example.com/a%20b?x=1#f", "http://localhost:8080/"].sample(random: rnd))
      when 11
        [SuperJSON::TypedArray.new("Float64Array", [0.1, Float::NAN, -0.0]),
         SuperJSON::TypedArray.new("Int16Array", [1, -2, 300]),
         SuperJSON::TypedArray.new("Uint8Array", [0, 255, 7]),
         SuperJSON::TypedArray.new("BigInt64Array", [SuperJSON::BigInt.new(1), SuperJSON::BigInt.new(-(2**63))])][rnd.rand(4)]
      when 12 then KEYS.sample(random: rnd)
      else 1.5
      end
    else
      case rnd.rand(6)
      when 0
        list = []
        pool << list
        rnd.rand(4).times { list << random_value(rnd, depth - 1, pool) }
        list
      when 1, 2
        hash = {}
        pool << hash
        rnd.rand(4).times { hash[KEYS.sample(random: rnd)] = random_value(rnd, depth - 1, pool) }
        hash
      when 3
        set = SuperJSON::JSSet.new
        pool << set
        rnd.rand(4).times { set << random_value(rnd, depth - 1, pool) }
        set
      when 4
        map = SuperJSON::JSMap.new
        pool << map
        rnd.rand(3).times { map[random_value(rnd, depth - 1, pool)] = random_value(rnd, depth - 1, pool) }
        map
      else
        error =
          if rnd.rand < 0.5
            SuperJSON::JSError.new(STRINGS.sample(random: rnd), name: %w[Error TypeError].sample(random: rnd))
          else
            SuperJSON::JSError.new(STRINGS.sample(random: rnd), name: %w[Error RangeError].sample(random: rnd),
                                                                cause: random_value(rnd, depth - 1, pool))
          end
        pool << error
        error
      end
    end
  end

  def test_javascript_reads_ruby_output
    cases = Array.new(CASES) do |i|
      dedupe = (i % 5).zero?
      value = random_value(Random.new(i), 4, [])
      { "dedupe" => dedupe, "text" => SuperJSON::Serializer.new(dedupe: dedupe).stringify(value) }
    end
    js = run_js(JSON.generate(cases), "roundtrip")
    unchanged = 0
    failures = cases.zip(js).filter_map do |c, out|
      # Both sides read the payload and write it again. A few graphs do not
      # survive superjson's own round trip, so the check is that Ruby and
      # JavaScript agree.
      ours =
        begin
          rewrite(c["text"], c["dedupe"])
        rescue StandardError
          nil
        end
      unchanged += 1 if out == c["text"]
      [c["text"], out, ours] unless out == ours
    end
    assert_empty failures.first(3), "#{failures.size} of #{cases.size} cases differ"
    assert_operator unchanged, :>=, cases.size * 0.95
  end
end

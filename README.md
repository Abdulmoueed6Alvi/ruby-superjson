# superjson for Ruby

Read and write [superjson](https://github.com/flightcontrol-hq/superjson)
payloads in Ruby.

superjson is the JavaScript library (about 22 million npm downloads a week)
that tRPC, Next.js and Blitz apps use to send what plain JSON loses: dates,
`Map`, `Set`, `bigint`, `undefined`, `NaN`, regular expressions, errors and
shared or circular references. When a Ruby or Rails service has to talk to
one of those apps, the payloads look like this:

```json
{"json":{"at":"2026-12-20T06:30:15.123Z","ids":["1","2"]},
 "meta":{"values":{"at":["Date"],"ids":["set",{"0":["bigint"],"1":["bigint"]}]},"v":1}}
```

This gem turns that into Ruby values and back, and writes **the same bytes
superjson writes**, so both sides can read each other's output.

```sh
gem install superjson
```

No dependencies. Ruby 3.0+.

## Quick start

```ruby
require "superjson"

text = SuperJSON.stringify({ "at" => Time.utc(2026, 12, 20, 6, 30), "tags" => Set["ruby", "trpc"], "big" => 2**70 })
# {"json":{"at":"2026-12-20T06:30:00.000Z","tags":["ruby","trpc"],"big":"1180591620717411303424"},
#  "meta":{"values":{"at":["Date"],"tags":["set"],"big":["bigint"]},"v":1}}

value = SuperJSON.parse(text)
value["at"]        # => 2026-12-20 06:30:00 UTC
value["big"] + 1   # => 1180591620717411303425
```

`serialize` / `deserialize` work with the `{"json" => ..., "meta" => ...}`
Hash instead of a string, which is what you need when the payload sits inside
a bigger JSON body (a tRPC response, say).

## Types

| JavaScript            | Ruby, writing                                     | Ruby, reading            |
|-----------------------|---------------------------------------------------|--------------------------|
| `Date`                | `Time`, `DateTime`, `Date`                        | `Time` in UTC            |
| `bigint`              | `SuperJSON::BigInt`, any Integer beyond ±(2⁵³−1)  | `SuperJSON::BigInt`      |
| `undefined`           | `SuperJSON::UNDEFINED`                            | `SuperJSON::UNDEFINED`   |
| `NaN`, `±Infinity`, `-0` | Float                                          | Float                    |
| `Map`                 | `SuperJSON::JSMap`, a Hash with non-string keys   | `SuperJSON::JSMap`       |
| `Set`                 | `SuperJSON::JSSet`, `Set`                         | `SuperJSON::JSSet`       |
| `RegExp`              | `SuperJSON::JSRegExp`, `Regexp`                   | `SuperJSON::JSRegExp`    |
| `URL`                 | `URI`, `SuperJSON::URL` (a String)                | `SuperJSON::URL`         |
| `Error`               | any exception (its `cause` too)                   | `SuperJSON::JSError`     |
| typed arrays          | `SuperJSON::TypedArray`                           | `SuperJSON::TypedArray`  |
| plain object / array  | Hash with String or Symbol keys, Array, Struct    | Hash (String keys), Array |

`SuperJSON::BigInt` works in arithmetic and comparisons like an Integer; call
`to_i` for a plain one. Plain Integers JavaScript cannot hold exactly are sent
as bigints, so nothing is lost; numbers in the payload that JavaScript would
read as imprecise come back as Floats, as `JSON.parse` would give them.

`JSMap` and `JSSet` keep insertion order and follow JavaScript's rules: keys
can be Hashes or Arrays, and only strings, numbers, booleans, `nil` and
bigints match by value; everything else matches by identity, as in a JS `Map`.
Hash keys are written in JavaScript's order (integer keys first), which keeps
the output byte-identical.

## Shared and circular references

```ruby
shared = { "id" => 1 }
node = { "a" => shared, "b" => shared }
node["self"] = node

back = SuperJSON.parse(SuperJSON.stringify(node))
back["a"].equal?(back["b"])   # => true
back["self"].equal?(back)     # => true
```

`SuperJSON::Serializer.new(dedupe: true)` writes a repeated object once and
`null` elsewhere, like superjson's `dedupe` option.

## Classes, custom types and symbols

```ruby
Point = Struct.new(:x, :y, keyword_init: true)

sj = SuperJSON::Serializer.new
sj.register_class(Point)                          # sent as ["class", "Point"]
sj.register_custom("decimal.js",                  # sent as ["custom", "decimal.js"]
                   applicable: ->(v) { v.is_a?(BigDecimal) },
                   serialize: ->(v) { v.to_s("F") },
                   deserialize: ->(v) { BigDecimal(v) })
sj.allow_error_props("code")                      # send error.code with exceptions

sj.parse(sj.stringify([Point.new(x: 1, y: 2), BigDecimal("9.99")]))
```

Use the identifiers the JavaScript side registered. `register_class` takes
`allow_props: [...]` to send only some attributes (instance variables or
Struct members), and `register_symbol(sentinel, "id")` maps a Ruby object to a
registered JavaScript symbol. Unregistered Structs are written as plain
objects.

## Talking to tRPC

With `transformer: superjson`, a query input goes in the URL as a superjson
payload and the answer's `result.data` is one too:

```ruby
query = URI.encode_www_form_component(SuperJSON.stringify({ "limit" => 10 }))
body = JSON.parse(Net::HTTP.get(URI("https://example.com/api/trpc/post.list?input=#{query}")))
posts = SuperJSON.deserialize(body["result"]["data"])
```

`examples/trpc_client.rb` shows the whole exchange without a network call.

## Compatibility

- Format: superjson 2.2 (`"v": 1` paths), and older payloads without `v`.
- Tested against superjson 2.2.7 on Node 22: thousands of random values with
  maps, sets, errors, typed arrays, odd keys and shared references are written
  by JavaScript and re-written by Ruby byte for byte, and the other way round.
- Like superjson, keys `__proto__`, `constructor` and `prototype` are refused.
- Dates have millisecond precision; unreadable dates are read as `nil`.
- Ruby's `Regexp::MULTILINE` (dot matches newline) is JavaScript's `s` flag.

## Development

```sh
bundle install
(cd test/js && npm install)    # superjson, for the cross-language tests
bundle exec rake test
```

Without Node the cross-language tests are skipped; `SUPERJSON_REQUIRE_JS=1`
makes them required (CI sets it).

## License

MIT. This gem is a port of superjson by Simon Knott and contributors (MIT).
It is not affiliated with the superjson project.

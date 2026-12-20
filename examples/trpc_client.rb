# frozen_string_literal: true

# Talks to a tRPC router that uses the superjson transformer, without a
# network call:
#
#   ruby -Ilib examples/trpc_client.rb

require "json"
require "set"
require "uri"
require "superjson"

# A query's input goes in the URL as a superjson payload.
input = { "since" => Time.utc(2026, 12, 1), "tags" => Set["ruby", "trpc"] }
puts "GET /api/trpc/post.list?input=#{URI.encode_www_form_component(SuperJSON.stringify(input))}"

# The answer is {"result":{"data": <superjson payload>}}.
body = '{"result":{"data":{"json":[{"id":"12345678901234567890","title":"Hi",' \
       '"createdAt":"2026-12-02T10:00:00.000Z"}],"meta":{"values":{"0.id":["bigint"],"0.createdAt":["Date"]},"v":1}}}}'
posts = SuperJSON.deserialize(JSON.parse(body)["result"]["data"])
posts.each { |post| puts "#{post['id'] + 1} #{post['title']} #{post['createdAt'].iso8601}" }

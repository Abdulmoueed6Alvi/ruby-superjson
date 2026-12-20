# frozen_string_literal: true

require_relative "lib/superjson/version"

Gem::Specification.new do |spec|
  spec.name = "superjson"
  spec.version = SuperJSON::VERSION
  spec.authors = ["Abdul Moueed Alvi"]
  spec.summary = "Read and write superjson payloads (tRPC, Next.js) in Ruby: dates, Maps, Sets, bigints and shared references."
  spec.description = "A Ruby port of superjson, the JavaScript serializer tRPC, Next.js and Blitz use. Turns Time, " \
                     "Set, big Integers, undefined, NaN, Regexp, URI, exceptions and shared or circular references " \
                     "into superjson's JSON and back, byte for byte compatible with the JavaScript library."
  spec.homepage = "https://github.com/Abdulmoueed6Alvi/ruby-superjson"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.0"

  spec.metadata = {
    "homepage_uri" => spec.homepage,
    "source_code_uri" => spec.homepage,
    "changelog_uri" => "#{spec.homepage}/blob/main/CHANGELOG.md",
    "bug_tracker_uri" => "#{spec.homepage}/issues",
    "rubygems_mfa_required" => "true"
  }

  spec.files = Dir["lib/**/*.rb"] + %w[README.md LICENSE CHANGELOG.md]
  spec.require_paths = ["lib"]
end

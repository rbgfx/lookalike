# frozen_string_literal: true

require "rspec/core"
require "rspec/expectations"
require_relative "../lookalike"

RSpec.configure { |config| config.include(Lookalike::Assertions) }

RSpec::Matchers.define(:match_snapshot) do |name = nil, **options|
  match { |actual| assert_snapshot(actual, name, **options) }
  match_when_negated { raise ArgumentError, "match_snapshot cannot be negated" }
end

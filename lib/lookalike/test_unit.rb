# frozen_string_literal: true

require "test/unit"
require_relative "../lookalike"

Lookalike::TestUnit.include(Lookalike::Assertions)
Test::Unit::TestCase.include(Lookalike::TestUnit)

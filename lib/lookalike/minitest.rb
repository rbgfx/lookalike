# frozen_string_literal: true

require "minitest"
require_relative "../lookalike"

Lookalike::Minitest.include(Lookalike::Assertions)
Minitest::Test.include(Lookalike::Minitest)

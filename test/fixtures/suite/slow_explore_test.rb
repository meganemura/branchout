# frozen_string_literal: true

# A suite whose explore sets timeout:, which is what its report must name.
require "branchout/coverage"
require "minitest/autorun"
require_relative "slow"
require "branchout"

class SlowExploreTest < Minitest::Test
  def test_explore
    File.write(ENV.fetch("REPORT_TO"), Branchout.explore("Slow.wait", within: self, requires: [], timeout: 0.2, inputs: [[0.01], [5]]))
  end
end

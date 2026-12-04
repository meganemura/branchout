# frozen_string_literal: true

module Slow
  def self.wait(seconds)
    sleep seconds
    seconds > 1 ? :long : :short
  end
end

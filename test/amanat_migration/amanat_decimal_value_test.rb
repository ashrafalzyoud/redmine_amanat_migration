# frozen_string_literal: true

require 'minitest/autorun'
require_relative '../../lib/redmine_amanat_migration/decimal_value'

class DecimalValueTest < Minitest::Test
  D = RedmineAmanatMigration::DecimalValue

  def test_positive_and_negative_detection
    assert D.positive?('0.001')
    assert D.positive?(' 12.5 ')
    refute D.positive?('0')
    refute D.positive?('-1')
    assert D.negative?('-0.001')
    refute D.negative?('0')
  end

  def test_blank_invalid_and_non_finite_values_are_neither
    ['', nil, 'abc', '1,5', 'NaN', 'Infinity', '-Infinity'].each do |text|
      refute D.positive?(text), text.inspect
      refute D.negative?(text), text.inspect
    end
  end

  def test_no_binary_float_rounding
    assert_equal BigDecimal('0.3'), D.parse('0.3')
    assert D.positive?('0.0000000000000000001')
  end
end

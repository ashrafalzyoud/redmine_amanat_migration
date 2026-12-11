# frozen_string_literal: true
require_relative 'test_helper'
class FinancialDeltaTest < Minitest::Test
  D = RedmineMyRules::Services::FinancialDelta
  def test_decimal_precision
    assert_equal BigDecimal('0.3'), D.decimal('0.1') + D.decimal('0.2')
  end
  def test_percentage
    assert_equal 75, D.percentage(D.decimal('75'), D.decimal('100'))
    assert_equal 0, D.percentage(D.decimal('12'), D.decimal('0'))
  end
  def test_default_is_disabled
    reset_settings!
    assert_nil D.capture(Object.new)
  end
end

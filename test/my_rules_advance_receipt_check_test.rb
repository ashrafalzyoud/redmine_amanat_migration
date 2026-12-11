# frozen_string_literal: true

require_relative 'test_helper'

# Standalone checks for the advance receipt balance rule. The previous Float
# implementation rejected exact-balance receipts because of binary rounding.
class AdvanceReceiptCheckTest < Minitest::Test
  Check = RedmineMyRules::Services::AdvanceReceiptCheck

  def evaluate(old:, amount:, balance:, paid:)
    Check.evaluate(old_amount: old, amount: amount,
                   balance_reader: -> { balance }, paid_reader: -> { paid })
  end

  def test_unchanged_amount_does_not_read_the_parent
    reader = -> { raise 'parent must not be read' }
    result = Check.evaluate(old_amount: '5.000', amount: '5', balance_reader: reader, paid_reader: reader)
    assert_equal :unchanged, result.status
  end

  def test_exact_remaining_balance_is_accepted_without_float_error
    # Float: 0.1 + 0.2 - 0.3 == 5.55e-17 > 0 and the receipt was wrongly rejected.
    result = evaluate(old: '0', amount: '0.2', balance: '0.3', paid: '0.1')
    assert_equal :ok, result.status
    assert_equal BigDecimal('0.1'), result.remainder
  end

  def test_receipt_above_the_balance_is_rejected_with_plain_decimal_balance
    result = evaluate(old: '0', amount: '100.001', balance: '100', paid: '0')
    assert_equal :exceeds, result.status
    assert_equal '100.0', result.balance.to_s('F')
  end

  def test_paid_amount_counts_against_the_balance
    assert_equal :exceeds, evaluate(old: '0', amount: '40', balance: '100', paid: '60.001').status
    assert_equal :ok, evaluate(old: '0', amount: '40', balance: '100', paid: '60').status
  end

  def test_blank_and_invalid_values_behave_like_zero_as_before
    result = evaluate(old: nil, amount: 'abc', balance: '', paid: nil)
    assert_equal :unchanged, result.status
    result = evaluate(old: '', amount: '10', balance: nil, paid: 'x')
    assert_equal :exceeds, result.status
  end

  def test_stored_balance_uses_plain_notation_rounded_to_three_places
    assert_equal '99.9', RedmineMyRules::Services::FinancialMath.stored_value(BigDecimal('99.9'))
    assert_equal '0.333', RedmineMyRules::Services::FinancialMath.stored_value(BigDecimal('1') / 3)
    refute_match(/e/i, RedmineMyRules::Services::FinancialMath.stored_value(BigDecimal('1234567.5')))
  end
end

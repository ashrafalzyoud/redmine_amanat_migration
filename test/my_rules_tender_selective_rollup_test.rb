# frozen_string_literal: true

require_relative 'test_helper'

# Standalone checks for the selective tender rollup (payment-only changes must
# not recompute observed/referral/savings) and for decimal-safe persistence.
class TenderSelectiveRollupTest < Minitest::Test
  F = RedmineMyRules::Rules::Rollups::FinancialRollups
  C = RedmineMyRules::Configuration
  M = RedmineMyRules::Services::FinancialMath
  SUM = RedmineMyRules::Services::CustomValueSum

  # Minimal stand-in for Redmine's Issue so no database is needed.
  unless defined?(::Issue)
    class ::Issue
      def self.where(*); :children_scope; end
    end
  end

  FakeIssue = Struct.new(:id, :parent_id, :tracker_id)

  def setup
    @item = FakeIssue.new(10, 99, C.tender_tracker_ids(:settlement).first)
    @observed = C.tender_field_id(:observed)
    @referral = C.tender_field_id(:referral)
    @paid = C.tender_field_id(:paid)
    @unpaid = C.tender_field_id(:unpaid)
    @submitted = C.tender_field_id(:submitted)
    @savings = C.tender_field_id(:savings)
    @asked_fields = nil
  end

  # Replace class-level collaborators for the duration of the block.
  def with_stubs(own: {}, totals: {})
    asked = ->(fields) { @asked_fields = fields }
    f_meta = F.singleton_class
    sum_meta = SUM.singleton_class
    f_orig = F.method(:stored_financial_values)
    sum_orig = SUM.method(:call_many)
    f_meta.send(:define_method, :stored_financial_values) { |_id, field_ids| own.slice(*field_ids) }
    sum_meta.send(:define_method, :call_many) do |scope:, field_ids:|
      asked.call(field_ids)
      field_ids.to_h { |id| [id, totals.fetch(id, BigDecimal('0'))] }
    end
    yield
  ensure
    f_meta.send(:define_method, :stored_financial_values, f_orig)
    sum_meta.send(:define_method, :call_many, sum_orig)
    F.send(:private_class_method, :stored_financial_values)
  end

  def test_refresh_accepts_roles_keyword
    # Regression: the caller passes roles:, which the method used to reject.
    with_stubs do
      result = F.tender_totals_plan(@item, roles: nil)
      assert_equal :ready, result[:status]
    end
    assert F.method(:refresh_tender_observed_for_issue).parameters.include?([:key, :roles])
  end

  def test_payment_roles_skip_observed_referral_and_savings
    totals = { @paid => BigDecimal('300'), @unpaid => BigDecimal('700'), @submitted => BigDecimal('50') }
    with_stubs(totals: totals) do
      plan = F.tender_totals_plan(@item, roles: %i[paid unpaid submitted])
      assert_equal :ready, plan[:status]
      assert_equal [@paid, @unpaid, @submitted].sort, plan[:parent_updates].keys.sort
      assert_nil plan[:savings_field]
      assert_nil plan[:issue_savings]
      assert_equal BigDecimal('300'), plan[:parent_updates][@paid]
    end
    assert_equal [@paid, @unpaid, @submitted].sort, @asked_fields.sort,
                 'only the payment fields may be summed for a payment-only change'
  end

  def test_default_recomputes_all_six_with_decimal_savings
    totals = { @observed => BigDecimal('1000.1'), @referral => BigDecimal('900.2'), @paid => BigDecimal('0'),
               @unpaid => BigDecimal('900.2'), @submitted => BigDecimal('0') }
    own = { @observed => '500.1', @referral => '400.0' }
    with_stubs(own: own, totals: totals) do
      plan = F.tender_totals_plan(@item)
      assert_equal 6, plan[:parent_updates].size
      assert_equal BigDecimal('99.9'), plan[:parent_updates][@savings]
      assert_equal BigDecimal('100.1'), plan[:issue_savings]
    end
  end

  def test_savings_is_zero_when_total_referral_is_zero
    with_stubs(totals: { @observed => BigDecimal('500'), @referral => BigDecimal('0') }) do
      plan = F.tender_totals_plan(@item)
      assert_equal BigDecimal('0'), plan[:parent_updates][@savings]
      assert_equal BigDecimal('0'), plan[:issue_savings]
    end
  end

  def test_savings_only_sums_observed_and_referral
    with_stubs(totals: { @observed => BigDecimal('10'), @referral => BigDecimal('4') }) do
      plan = F.tender_totals_plan(@item, roles: [:savings])
      assert_equal({ @savings => BigDecimal('6') }, plan[:parent_updates])
    end
    assert_equal [@observed, @referral].sort, @asked_fields.sort
  end

  def test_empty_or_unknown_roles_do_nothing
    with_stubs do
      assert_equal :no_roles, F.tender_totals_plan(@item, roles: [])[:status]
      assert_equal :no_roles, F.tender_totals_plan(@item, roles: [:bogus])[:status]
    end
  end

  def test_stored_value_is_plain_decimal_never_scientific
    refute_match(/e/i, M.stored_value(BigDecimal('1500000')))
    assert_equal '1500000.0', M.stored_value(BigDecimal('1500000'))
    assert_equal '0.3', M.stored_value(BigDecimal('0.1') + BigDecimal('0.2'))
    assert_equal '1111.0', M.stored_value(1111.0)
  end
end

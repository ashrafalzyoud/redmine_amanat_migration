# frozen_string_literal: true

require_relative 'test_helper'

class FinancialCalculationTest < Minitest::Test
  F = RedmineMyRules::Rules::Rollups::FinancialRollups
  C = RedmineMyRules::Configuration

  def rule(name)
    F.send(:configured_tender_rule, F::RULES.find { |r| r[:workflow] == name })
  end

  def stored(map)
    ->(field_id) { map.fetch(field_id, 0.0) }
  end

  def test_company_referral_also_refreshes_unpaid_as_referral_minus_paid
    r = rule('طريقة احتساب احالة العطاء')
    out = F.compute_updates(r, 1111.0, &stored(C.tender_field_id(:observed) => 1_650_000.0, C.tender_field_id(:paid) => 0.0))
    assert_equal 1111.0, out[C.tender_field_id(:referral)]
    assert_equal 1_648_889.0, out[C.tender_field_id(:savings)]
    assert_equal 1111.0, out[C.tender_field_id(:unpaid)]
    partly = F.compute_updates(r, 1111.0, &stored(C.tender_field_id(:observed) => 1_650_000.0, C.tender_field_id(:paid) => 100.0))
    assert_equal 1011.0, partly[C.tender_field_id(:unpaid)]
  end

  def test_savings_is_zero_without_referral_and_observed_minus_referral_with_one
    r = rule('طريقة احتساب احالة العطاء')
    observed = { C.tender_field_id(:observed) => 1_650_000.0 }
    assert_equal 0.0, F.compute_updates(r, 0.0, &stored(observed))[C.tender_field_id(:savings)]
    assert_equal 1_648_889.0, F.compute_updates(r, 1111.0, &stored(observed))[C.tender_field_id(:savings)]
  end

  def test_tender_referral_sets_target_and_savings
    r = rule('طريقة احتساب احالة العطاء')
    out = F.compute_updates(r, 1000.0, &stored(C.tender_field_id(:observed) => 1200.0))
    assert_equal 1000.0, out[C.tender_field_id(:referral)]
    assert_equal 200.0, out[C.tender_field_id(:savings)] # observed - total
  end

  def test_tender_payments_unpaid_is_referral_minus_paid
    r = rule('طريقة احتساب مسدد العطاءات')
    out = F.compute_updates(r, 300.0, &stored(C.tender_field_id(:referral) => 1000.0))
    assert_equal 300.0, out[C.tender_field_id(:paid)]
    assert_equal 700.0, out[C.tender_field_id(:unpaid)]
  end

  def test_submitted_rule_writes_only_its_own_total
    r = rule('طريقة مرفوع تسديد عطاءات')
    out = F.compute_updates(r, 55.5) { raise 'must not read stored values' }
    assert_equal({ C.tender_field_id(:submitted) => 55.5 }, out)
  end

  def test_advance_referral_uses_total_minus_observed
    r = F::RULES.find { |x| x[:workflow] == 'طريقة احتساب احالة السلف' }
    observed = C.id(:fields, :observed_value)
    out = F.compute_updates(r, 100.0, &stored(observed => 30.0))
    assert_equal 70.0, out[C.id(:fields, :referral_remaining)] # total - observed
  end

  def test_direct_purchase_copies_and_derives
    r = F::RULES.find { |x| x[:workflow] == 'طريقة احتساب فاتورة الشراء المباشر' }
    observed = C.id(:fields, :observed_value)
    out = F.compute_updates(r, 40.0, &stored(observed => 100.0))
    referral = C.id(:fields, :referral_value)
    assert_equal 100.0, out[referral] # set from observed
    assert_equal 60.0, out[C.id(:fields, :unpaid_amount)]  # referral - paid total
    assert_equal 60.0, out[C.id(:fields, :referral_remaining)] # copy of unpaid
  end

  def test_negative_results_are_preserved
    r = rule('طريقة احتساب مسدد العطاءات')
    out = F.compute_updates(r, 1500.0, &stored(C.tender_field_id(:referral) => 1000.0))
    assert_equal(-500.0, out[C.tender_field_id(:unpaid)])
  end

  def test_settlement_can_refresh_position_without_a_child_rollup_workflow
    refresh = RedmineMyRules::Services::TenderFinancialRefresh

    refute refresh.send(:no_required_rollup_enabled?, [], [])
    assert refresh.send(:no_required_rollup_enabled?, ['طريقة احتساب احالة العطاء'], [])
    refute refresh.send(:no_required_rollup_enabled?, ['طريقة احتساب احالة العطاء'], ['طريقة احتساب احالة العطاء'])
  end

  def test_noop_financial_values_are_not_written_again
    math = RedmineMyRules::Services::FinancialMath

    assert math.same_numeric_value?('10.000', 10)
    refute math.same_numeric_value?(nil, 0)
    refute math.same_numeric_value?('10.001', 10)
  end

  def test_stored_value_rounds_floating_point_results_like_the_rollup_writer
    math = RedmineMyRules::Services::FinancialMath
    calculated = 1000.1 - 300.2

    assert_equal 699.9, math.stored_value(calculated)
    assert math.same_numeric_value?('699.9', math.stored_value(calculated))
  end

  def test_progress_flash_names_completed_steps_and_failure_reason
    refresh = RedmineMyRules::Services::TenderFinancialRefresh
    message = refresh.send(:partial_progress_message, ['الدفعة #10 محفوظة', 'الشركة #20 تم تحديثها'], 'قاعدة التجميع غير مفعلة')

    assert_includes message, 'الدفعة #10 محفوظة'
    assert_includes message, 'الشركة #20 تم تحديثها'
    assert_includes message, 'قاعدة التجميع غير مفعلة'
  end

  def test_progress_flash_displays_all_six_financial_totals
    refresh = RedmineMyRules::Services::TenderFinancialRefresh
    snapshot = {
      'observed(456)' => 100,
      'referral(458)' => 90,
      'paid(459)' => 30,
      'unpaid(460)' => 60,
      'submitted(488)' => 25,
      'savings(465)' => 10
    }
    text = refresh.send(:summary_text, snapshot)

    ['المرصود', 'الإحالة', 'المسدد', 'غير المسدد', 'المرفوع للتسديد', 'الوفر'].each do |label|
      assert_includes text, label
    end
  end
end

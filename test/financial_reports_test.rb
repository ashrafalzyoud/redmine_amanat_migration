# frozen_string_literal: true

require_relative 'test_helper'
require_relative '../lib/redmine_amanat_migration/financial_reports'

class FinancialReportsTest < Minitest::Test
  R = RedmineAmanatMigration::FinancialReports
  Issue = Struct.new(:id)

  def row(id, budget:, observed:, referral: 0, paid: 0, unpaid: 0, submitted: 0, remaining: nil, savings: nil)
    remaining ||= BigDecimal(budget.to_s) - BigDecimal(observed.to_s)
    savings ||= BigDecimal(observed.to_s) - BigDecimal(referral.to_s)
    { issue: Issue.new(id),
      totals: { observed: observed, referral: referral, paid: paid, unpaid: unpaid, submitted: submitted, savings: savings },
      overview_values: { annual_budget: budget, remaining_budget: remaining } }
  end

  def test_health_flags_each_problem
    rows = [row(1, budget: 100, observed: 80, referral: 50, paid: 20),
            row(2, budget: 100, observed: 120, referral: 150, paid: 160),
            row(3, budget: 0, observed: 10, referral: 10),
            row(4, budget: 100, observed: 50, referral: 10, remaining: 99, savings: 0)]
    found = R.health(rows).to_h { |item| [item[:row][:issue].id, item[:codes]] }
    refute found.key?(1), 'a consistent position has no findings'
    assert_equal %i[negative_remaining negative_savings paid_exceeds_referral], found[2]
    assert_includes found[3], :observed_without_budget
    assert_includes found[4], :stored_remaining_mismatch
    assert_includes found[4], :stored_savings_mismatch
  end

  # Savings = observed of the referred items - total referral: 60 - 50 = 10.
  # The position's whole observed (100, with 40 unreferred) must not be used.
  def test_savings_use_only_the_observed_of_referred_items
    stored = row(1, budget: 200, observed: 100, referral: 50, savings: 10)
    refute_includes R.health([stored.merge(referred_observed: 60)]).flat_map { |f| f[:codes] }, :stored_savings_mismatch
    assert_includes R.health([stored]).flat_map { |f| f[:codes] }, :stored_savings_mismatch,
                    'without the referred observed the old whole-observed formula is used'
    assert_equal BigDecimal('10'), R.savings_of(R.figures(stored.merge(referred_observed: 60)))
  end

  def test_alerts_and_closing_use_the_same_savings
    stored = row(1, budget: 200, observed: 100, referral: 50, savings: 10).merge(referred_observed: 40)
    found = R.alerts([stored], R.alert_thresholds({}))
    assert_equal 1, found[:savings].size, '40 - 50 is negative savings'
    assert_equal BigDecimal('-10'), found[:savings].first[:alert_savings]
  end

  def test_health_uses_exact_decimals
    ok = row(1, budget: 0.3, observed: 0.1 + 0.2)
    assert_empty R.health([ok]), '0.1 + 0.2 must not look like an overrun'
  end

  def test_forecast_projects_year_end_and_exhaustion
    today = Date.new(2026, 4, 10) # 100 days into the year
    rows = [row(1, budget: 1000, observed: 400), row(2, budget: 1000, observed: 100), row(3, budget: 1000, observed: 1200)]
    result = R.forecast(rows, today: today).to_h { |r| [r[:row][:issue].id, r] }
    assert_equal 100, result[1][:elapsed_days]
    assert_equal :will_exceed, result[1][:status]
    assert_equal BigDecimal('1460.0'), result[1][:projected]
    assert_equal Date.new(2026, 1, 1) + 250, result[1][:exhaustion_date]
    assert_equal :ok, result[2][:status]
    assert_equal :over, result[3][:status]
    assert_equal BigDecimal('40.0'), result[1][:consumed_pct]
  end

  def test_forecast_without_spend_or_budget_has_no_exhaustion_date
    zero_spend = R.forecast([row(1, budget: 100, observed: 0)], today: Date.new(2026, 6, 1)).first
    assert_nil zero_spend[:exhaustion_date]
    no_budget = R.forecast([row(2, budget: 0, observed: 5)], today: Date.new(2026, 6, 1)).first
    assert_nil no_budget[:exhaustion_date]
    assert_nil no_budget[:consumed_pct]
  end

  def test_forecast_honours_a_non_january_year_start
    result = R.forecast([row(1, budget: 100, observed: 10)], today: Date.new(2026, 2, 1), year_start_month: 7).first
    assert_equal Date.new(2025, 7, 1), result[:year_start]
  end

  def reserve(type, year, total, observed)
    { budget_type: type, fields: { reserve_year: year, annual_total: total, observed: observed, referral: 0, paid: 0, remaining: total - observed } }
  end

  def test_compare_years_groups_and_computes_change
    data = R.compare_years([reserve('1 / 2', '2025', 100, 50), reserve('1 / 2', '2026', 150, 60),
                            reserve('1 / 2', '2026', 50, 40), reserve('3 / 4', '2026', 10, 1)])
    group = data.find { |g| g[:budget_type] == '1 / 2' }
    assert_equal %w[2025 2026], group[:years].map { |y| y[:year] }
    assert_equal BigDecimal('200'), group[:years][1][:annual_total]
    assert_equal BigDecimal('100.0'), group[:years][1][:annual_total_pct]
    assert_equal BigDecimal('100.0'), group[:years][1][:observed_pct]
    assert_nil group[:years][0][:annual_total_pct]
  end

  def test_plan_is_what_if_only
    rows = [row(1, budget: 100, observed: 80), row(2, budget: 50, observed: 20)]
    plan = R.plan(rows, growth_percent: '10', basis: :observed)
    assert_equal [BigDecimal('88.0'), BigDecimal('22.0')], plan[:lines].map { |l| l[:proposed] }
    assert_equal BigDecimal('110.0'), plan[:totals][:proposed]
    assert_equal BigDecimal('-40.0'), plan[:totals][:change]
    budget_based = R.plan(rows, growth_percent: '-50', basis: :budget)
    assert_equal BigDecimal('75.0'), budget_based[:totals][:proposed]
    assert_equal BigDecimal('0'), R.plan(rows, growth_percent: 'abc')[:growth], 'unparseable growth means zero growth'
  end

  def test_closing_report_readiness_and_totals
    rows = [row(1, budget: 100, observed: 80, referral: 80, paid: 80, unpaid: 0),
            row(2, budget: 100, observed: 80, referral: 80, paid: 30, unpaid: 50)]
    report = R.closing_report(rows)
    assert_equal 1, report[:ready_count]
    assert_equal [:unpaid_open], report[:lines][1][:flags]
    assert_equal BigDecimal('50'), report[:lines][1][:outstanding]
    assert_equal BigDecimal('200'), report[:totals][:budget]
  end

  def test_csv_is_spreadsheet_safe
    rows = [row(1, budget: 100, observed: 10)]
    csv = R.closing_csv(R.closing_report(rows), label_for: ->(_row) { '=HYPERLINK("x")' })
    assert_includes csv, "\"'=HYPERLINK"
    refute_match(/e[+-]?\d/i, csv.lines[1].split(',')[1..3].join)
  end
  PositionIssue = Struct.new(:id, :parent_id)

  def test_unlinked_flags_missing_reserve_parent_and_missing_item_relation
    rows = [{ issue: PositionIssue.new(1, 900) }, { issue: PositionIssue.new(2, nil) },
            { issue: PositionIssue.new(3, 900) }, { issue: PositionIssue.new(4, 777) }]
    found = R.unlinked(rows, related_ids: [1, 2], reserve_ids: [900]).to_h { |f| [f[:row][:issue].id, f[:codes]] }
    refute found.key?(1), 'parented by a reserve and related to an item is fine'
    assert_equal %i[no_reserve_parent], found[2]
    assert_equal %i[no_related_item], found[3]
    assert_equal %i[no_reserve_parent no_related_item], found[4]
  end

  def test_unlinked_is_empty_when_everything_is_wired
    rows = [{ issue: PositionIssue.new(1, 900) }]
    assert_empty R.unlinked(rows, related_ids: [1], reserve_ids: [900])
  end
end

class FinancialAlertsTest < Minitest::Test
  R = RedmineAmanatMigration::FinancialReports
  Issue = Struct.new(:id)

  def row(id, budget:, observed:, referral: 0)
    { issue: Issue.new(id),
      totals: { observed: observed, referral: referral, paid: 0, unpaid: 0, submitted: 0, savings: 0 },
      overview_values: { annual_budget: budget, remaining_budget: 0 } }
  end

  def defaults = R.alert_thresholds({})

  def ids(list) = list.map { |r| r[:issue].id }

  def test_default_thresholds_alert_only_on_negative_amounts
    found = R.alerts([row(1, budget: 100, observed: 120), row(2, budget: 100, observed: 100), row(3, budget: 100, observed: 50, referral: 60)], defaults)
    assert_equal [1], ids(found[:remaining])
    assert_equal [3], ids(found[:savings])
    assert_empty found[:low_percent]
  end

  def test_remaining_threshold_is_configurable
    thresholds = R.alert_thresholds('alert_remaining_below' => '500')
    found = R.alerts([row(1, budget: 1000, observed: 700), row(2, budget: 1000, observed: 400)], thresholds)
    assert_equal [1], ids(found[:remaining])
  end

  def test_percentage_alert_flags_positions_close_to_exhausted_but_not_negative
    thresholds = R.alert_thresholds('alert_remaining_percent_below' => '10')
    found = R.alerts([row(1, budget: 1000, observed: 950), row(2, budget: 1000, observed: 500), row(3, budget: 1000, observed: 1100), row(4, budget: 0, observed: 0)], thresholds)
    assert_equal [1], ids(found[:low_percent])      # 5% left
    assert_equal [3], ids(found[:remaining])        # negative goes to its own list, not both
    assert_in_delta 5.0, found[:low_percent].first[:alert_remaining_percent].to_f, 0.001
  end

  def test_percentage_alert_is_off_when_blank
    assert_nil defaults[:remaining_percent_below]
    assert_empty R.alerts([row(1, budget: 1000, observed: 999)], defaults)[:low_percent]
  end

  def test_amounts_are_exact_decimals
    found = R.alerts([row(1, budget: '0.3', observed: '0.1'.to_d + '0.2'.to_d)], defaults) rescue nil
    found = R.alerts([row(1, budget: BigDecimal('0.3'), observed: BigDecimal('0.1') + BigDecimal('0.2'))], defaults)
    assert_empty found[:remaining], '0.1 + 0.2 must equal 0.3 exactly'
  end

  def d(value) = BigDecimal(value.to_s)

  def test_item_stats_counts_and_percentages
    items = [
      [1, d(0), d(0)],      # not submitted
      [52, d(0), d(0)],     # canceled
      [2, d(80), d(0)],     # referred, nothing paid: supply
      [7, d(100), d(40)],   # partial
      [8, d(50), d(50)],    # fully paid
      [2, d(0), d(0)]       # submitted, not referred
    ]
    stats = RedmineAmanatMigration::FinancialReports.item_stats(items)
    assert_equal({ total: 6, canceled: 1, window: 5, not_submitted: 1, submitted: 4, referred: 3, not_referred: 1,
                   supply: 1, partial: 1, fully_paid: 1 }, stats.slice(:total, :canceled, :window, :not_submitted, :submitted, :referred, :not_referred, :supply, :partial, :fully_paid))
    assert_equal BigDecimal('80.0'), stats[:plan_percent]
    assert_equal BigDecimal('60.0'), stats[:referral_percent]
    assert_equal BigDecimal('20.0'), stats[:achievement_percent]
  end

  def test_item_stats_of_an_empty_position_is_all_zero
    stats = RedmineAmanatMigration::FinancialReports.item_stats([])
    assert_equal 0, stats[:window]
    assert_equal BigDecimal('0'), stats[:plan_percent]
  end
end

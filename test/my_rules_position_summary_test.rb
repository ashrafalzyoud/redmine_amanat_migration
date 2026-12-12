# frozen_string_literal: true

require_relative 'test_helper'
require 'bigdecimal'
require_relative '../lib/redmine_amanat_migration/position_summary'

class PositionSummaryMathTest < Minitest::Test
  S = RedmineAmanatMigration::PositionSummary

  def d(value) = BigDecimal(value.to_s)

  def test_actual_comes_from_companies_and_paid_payments_only
    companies = [
      { referral: '1000', payments: [{ paid: '300', submitted: '300', paid_status: true },
                                     { paid: '200', submitted: '200', paid_status: false }] },
      { referral: '500', payments: [{ paid: '100', submitted: '150', paid_status: true }] }
    ]
    actual = S.actual_from_branches('1700', companies)
    assert_equal d(1700), actual[:observed]
    assert_equal d(1500), actual[:referral]
    assert_equal d(400), actual[:paid]
    assert_equal d(1100), actual[:unpaid]
    assert_equal d(650), actual[:submitted]
  end

  def test_an_item_without_branches_has_its_whole_observed_unpaid
    actual = S.actual_from_branches('90', [])
    assert_equal d(90), actual[:observed]
    assert_equal d(90), actual[:unpaid]
    assert_equal [d(0)] * 3, [actual[:referral], actual[:paid], actual[:submitted]]
  end

  def test_referred_but_unpaid_item_has_the_referral_unpaid
    actual = S.actual_from_branches('1000', [{ referral: '400', payments: [] }])
    assert_equal d(400), actual[:unpaid]
  end

  def test_unpaid_rule_matches_the_workflow
    assert_equal d(50), S.unpaid_for(d(50), d(0), d(0))
    assert_equal d(30), S.unpaid_for(d(50), d(30), d(0))
    assert_equal d(10), S.unpaid_for(d(50), d(30), d(20))
  end

  def test_equal_values_need_no_update
    stored = { observed: d(10), referral: d(5), paid: d(2), unpaid: d(3), submitted: d(2) }
    assert_empty S.differing_roles(stored, stored.dup)
  end

  def test_a_difference_names_the_roles
    stored = { observed: d(10), referral: d(5), paid: d(0), unpaid: d(5), submitted: d(0) }
    actual = stored.merge(paid: d(2), unpaid: d(3))
    assert_equal %i[paid unpaid], S.differing_roles(stored, actual)
  end

  def test_rounding_noise_below_a_thousandth_is_ignored
    assert_empty S.differing_roles({ paid: '1.0004' }, { paid: '1.0000' })
  end

  def test_blank_and_junk_count_as_zero
    assert_equal d(0), S.decimal(nil)
    assert_equal d(0), S.decimal('abc')
    assert_equal d('12.5'), S.decimal(' 12.5 ')
  end

  def test_totals_sum_the_stored_line
    rows = [{ stored: { observed: d(1), referral: d(2), paid: d(3), unpaid: d(4), submitted: d(5) } },
            { stored: { observed: d(10), referral: d(20), paid: d(30), unpaid: d(40), submitted: d(50) } }]
    totals = S.sum_rows(rows, :stored)
    assert_equal [d(11), d(22), d(33), d(44), d(55)], totals.values_at(:observed, :referral, :paid, :unpaid, :submitted)
  end
end

class ItemRebuildTest < Minitest::Test
  R = RedmineMyRules::Services::ItemRebuild
  Rec = Struct.new(:id) do
    def instance_variable_set(*) = super
  end

  class RollbackError < StandardError; end

  class FakeIssueClass
    class << self
      attr_accessor :rolled_back

      def transaction(requires_new: false)
        yield
      rescue RollbackError
        self.rolled_back = true
        nil
      end
    end
  end

  def setup
    FakeIssueClass.rolled_back = false
    @had_issue = Object.const_defined?(:Issue)
    @old = Object.const_get(:Issue) if @had_issue
    Object.send(:remove_const, :Issue) if @had_issue
    Object.const_set(:Issue, FakeIssueClass)
    @had_ar = defined?(::ActiveRecord::Rollback)
    Object.const_set(:ActiveRecord, Module.new) unless defined?(::ActiveRecord)
    ::ActiveRecord.const_set(:Rollback, RollbackError) unless @had_ar
  end

  def teardown
    Object.send(:remove_const, :Issue)
    Object.const_set(:Issue, @old) if @had_issue
    ::ActiveRecord.send(:remove_const, :Rollback) unless @had_ar
  end

  def test_plan_runs_every_leaf_then_the_last_again_then_a_branch
    item = Rec.new(1)
    a = Rec.new(10)
    b = Rec.new(20)
    leaves = { 10 => Rec.new(11), 20 => Rec.new(21) }
    plan = R.plan_for(item, branches: [a, b], leaf_of: ->(branch) { leaves[branch.id] })
    assert_equal [11, 21, 21, 10], plan.map(&:id)
  end

  def test_a_single_branch_is_not_repeated
    plan = R.plan_for(Rec.new(1), branches: [Rec.new(10)], leaf_of: ->(_b) { Rec.new(11) })
    assert_equal [11, 10], plan.map(&:id)
  end

  def test_branches_without_leaves_still_run_the_first_branch
    plan = R.plan_for(Rec.new(1), branches: [Rec.new(10), Rec.new(20)], leaf_of: ->(_b) { nil })
    assert_equal [10], plan.map(&:id)
  end

  def test_an_item_without_branches_runs_itself
    plan = R.plan_for(Rec.new(1), branches: [], leaf_of: ->(_b) { nil })
    assert_equal [1], plan.map(&:id)
  end

  def test_every_run_forces_the_paid_total_and_success_is_reported
    seen = []
    runner = lambda do |issue|
      seen << issue.instance_variable_get(R::FORCE_PAID_IVAR)
      :success
    end
    result = R.call(Rec.new(1), plan: [Rec.new(2), Rec.new(3)], runner: runner)
    assert result[:ok]
    assert_equal 2, result[:runs]
    assert_equal [true, true], seen
    refute FakeIssueClass.rolled_back
  end

  def test_a_failing_step_rolls_everything_back_and_names_it
    runner = ->(issue) { issue.id == 3 ? :error : :success }
    result = R.call(Rec.new(1), plan: [Rec.new(2), Rec.new(3), Rec.new(4)], runner: runner)
    refute result[:ok]
    assert_equal 3, result[:failed_issue_id]
    assert_equal :error, result[:failed_status]
    assert_equal 2, result[:runs]
    assert FakeIssueClass.rolled_back
  end

  def test_partial_success_is_accepted
    result = R.call(Rec.new(1), plan: [Rec.new(2)], runner: ->(_i) { :partial_success })
    assert result[:ok]
  end
end

class FamilyValuesTest < Minitest::Test
  R = RedmineMyRules::Services::ItemRebuild

  def d(value) = BigDecimal(value.to_s)

  def test_direct_purchase_refers_the_whole_observed_and_pays_only_paid_payments
    payments = [{ paid: '40', submitted: '40', paid_status: true },
                { paid: '30', submitted: '30', paid_status: false }]
    v = R.family_values('direct_purchase', observed: '100', stored_referral: '0', branches: payments)
    assert_equal d(100), v[:referral]
    assert_equal d(40), v[:paid]
    assert_equal d(60), v[:unpaid]
    assert_equal d(70), v[:submitted]
  end

  def test_direct_purchase_without_payments_keeps_its_stored_referral_and_has_nothing_paid
    v = R.family_values('direct_purchase', observed: '100', stored_referral: '25', branches: [])
    assert_equal d(25), v[:referral]
    assert_equal d(0), v[:paid]
    assert_equal d(25), v[:unpaid]
    assert_equal d(0), v[:submitted]
  end

  def test_direct_purchase_with_no_referral_and_no_payments_has_all_observed_unpaid
    v = R.family_values('direct_purchase', observed: '100', stored_referral: nil, branches: [])
    assert_equal d(100), v[:unpaid]
  end

  def test_advances_sum_the_referral_of_the_advances_and_the_paid_receipts
    advances = [
      { referral: '1000', payments: [{ paid: '300', submitted: '300', paid_status: true },
                                     { paid: '200', submitted: '200', paid_status: false }] },
      { referral: '500', payments: [{ paid: '100', submitted: '150', paid_status: true }] }
    ]
    v = R.family_values('advances', observed: '1700', stored_referral: '0', branches: advances)
    assert_equal d(1500), v[:referral]
    assert_equal d(400), v[:paid]
    assert_equal d(1100), v[:unpaid]
    assert_equal d(650), v[:submitted]
  end

  def test_advances_referred_but_unpaid_have_the_referral_unpaid
    v = R.family_values('advances', observed: '1000', stored_referral: '0', branches: [{ referral: '400', payments: [] }])
    assert_equal d(400), v[:unpaid]
  end

  def test_advance_item_without_branches_keeps_the_stored_referral
    v = R.family_values('advances', observed: '90', stored_referral: '30', branches: [])
    assert_equal d(30), v[:referral]
    assert_equal d(30), v[:unpaid]
    v = R.family_values('advances', observed: '90', stored_referral: '', branches: [])
    assert_equal d(90), v[:unpaid]
  end

  def test_blank_and_junk_values_count_as_zero
    payments = [{ paid: nil, submitted: 'abc', paid_status: true }]
    v = R.family_values('direct_purchase', observed: nil, stored_referral: nil, branches: payments)
    assert_equal [d(0)] * 5, v.values_at(:observed, :referral, :paid, :unpaid, :submitted)
  end

  FakeProject = Struct.new(:modules) do
    def module_enabled?(name) = modules.include?(name)
  end

  def test_family_comes_from_the_enabled_module_and_tenders_win
    assert_equal 'tenders', R.family_for(FakeProject.new(%w[tenders advances]))
    assert_equal 'advances', R.family_for(FakeProject.new(%w[advances]))
    assert_equal 'direct_purchase', R.family_for(FakeProject.new(%w[direct_purchase]))
    assert_nil R.family_for(FakeProject.new([]))
    assert_nil R.family_for(nil)
  end
end

class PositionSummaryStatusTest < Minitest::Test
  S = RedmineAmanatMigration::PositionSummary
  Result = S::Result

  def d(value) = BigDecimal(value.to_s)

  def zero = { observed: d(0), referral: d(0), paid: d(0), unpaid: d(0), submitted: d(0) }

  def row(stored, actual)
    { stored: stored, actual: actual, differing: actual ? S.differing_roles(stored, actual) : [] }
  end

  def result(rows, position_values, tender: true)
    Result.new(rows: rows, totals: S.sum_rows(rows, :stored), position_values: position_values, tender_family: tender,
               differences: [], truncated: false)
  end

  def test_everything_equal_needs_no_update
    values = zero.merge(observed: d(10), unpaid: d(10))
    status = S.status_for(result([row(values, values.dup)], values.dup))
    refute status.needs_update
    assert_empty status.differing_items
  end

  def test_a_differing_item_needs_update
    stored = zero.merge(observed: d(10), unpaid: d(10))
    actual = zero.merge(observed: d(10), unpaid: d(4), referral: d(10), paid: d(6))
    status = S.status_for(result([row(stored, actual)], stored.dup))
    assert status.needs_update
    assert_equal 1, status.differing_items.size
  end

  def test_position_written_values_differing_from_the_items_needs_update
    values = zero.merge(observed: d(10), unpaid: d(10))
    status = S.status_for(result([row(values, values.dup)], values.merge(observed: d(99))))
    assert status.position_differs
    assert status.needs_update
  end

  def test_actual_totals_are_the_sum_of_actual_lines
    a = zero.merge(observed: d(1), referral: d(2))
    b = zero.merge(observed: d(10), referral: d(20))
    status = S.status_for(result([row(a, a.dup), row(b, b.dup)], zero))
    assert_equal d(11), status.actual_totals[:observed]
    assert_equal d(22), status.actual_totals[:referral]
  end

  def test_non_tender_family_has_no_actual_totals_and_compares_stored_sums
    values = zero.merge(observed: d(5))
    status = S.status_for(result([row(values, nil)], values.dup, tender: false))
    assert_nil status.actual_totals
    refute status.needs_update
  end

  def blocked_result(observed, annual)
    big = { issue: Struct.new(:id).new(103_435), stored: zero.merge(observed: d(observed)), actual: zero.merge(observed: d(observed)), differing: [] }
    Result.new(rows: [big], totals: S.sum_rows([big], :stored), position_values: zero.merge(observed: d(100)), tender_family: true,
               differences: [], truncated: false, annual_budget: d(annual))
  end

  def test_observed_above_the_annual_allocation_blocks_the_update
    status = S.status_for(blocked_result(1_321_564_654, 3_250_000))
    assert status.blocked?
    refute status.updatable?
    assert_includes status.blocked_reason, '#103435'
  end

  def test_observed_within_the_allocation_is_not_blocked
    status = S.status_for(blocked_result(2_000_000, 3_250_000))
    refute status.blocked?
    assert status.updatable?
  end

  def test_no_allocation_means_no_block
    status = S.status_for(blocked_result(5, 0))
    refute status.blocked?
  end

  def test_refresh_does_nothing_when_blocked
    result = blocked_result(1_321_564_654, 3_250_000)
    outcome = S.refresh!(result)
    refute outcome[:ok]
    assert outcome[:blocked]
    assert_equal 0, outcome[:items]
  end
end

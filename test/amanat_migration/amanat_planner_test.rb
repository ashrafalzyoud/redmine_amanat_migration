# frozen_string_literal: true
require 'minitest/autorun'
require_relative '../../lib/redmine_amanat_migration/planner'

module RedmineAmanatMigration
  class Error < StandardError; end unless const_defined?(:Error)

  class PlannerTest < Minitest::Test
    OPT = {item_migrated_status_id: 90, company_migrated_status_id: 91, company_fully_paid_status_id: 92, savings_field_id: 295}.freeze
    def i(id, state = 1, budget: 100, award: 80, paid: 20, unpaid: 60, raised: 30)
      { id: id, status_id: state, cf: {68 => budget.to_s, 294 => award.to_s,
                                      292 => paid.to_s, 293 => unpaid.to_s, 239 => raised.to_s} }
    end

    def plan(*companies)
      Planner.new(item: i(10, 6, unpaid: 70), companies: companies, closed_ids: [8], options: OPT)
    end

    def co(id, payments = [])
      { issue: i(id, 5, paid: 20, unpaid: 60), payments: payments }
    end

    def test_case_1_issue_without_companies
      p = plan
      assert_equal :no_company, p.scenario
      assert_equal({status_id: 90, 68 => '0', 293 => '0'}, p.item_old)
      assert_equal({}, p.item_new)
    end

    def test_case_2_multiple_companies_without_payments
      p = plan(co(20), co(21))
      assert_equal :companies_only, p.scenario
      assert_equal({status_id: 90, 68 => '0', 294 => '0', 293 => '0', 295 => '0'}, p.item_old)
      assert_equal({68 => '80', 293 => '0', 295 => '0'}, p.item_new)
      assert_equal({status_id: 91, 293 => '0', 294 => '0'}, p.company_old(p.companies.first))
      assert_equal({}, p.company_new(p.companies.first))
      assert_equal({companies: 2, payments: 0, open_payments: 0, closed_payments: 0}, p.totals)
    end

    def test_case_2_exact_reported_values_and_other_fields_unchanged
      original = i(10, 6, budget: '60000', award: '1000', paid: '0', unpaid: '1000', raised: '0')
      original[:cf][295] = '59000'
      company = {issue: i(20, 5, budget: '1000', award: '1000', paid: '0', unpaid: '1000', raised: '0'), payments: []}
      plan = Planner.new(item: original, companies: [company], closed_ids: [], options: OPT)
      assert_equal :companies_only, plan.scenario
      assert_equal({status_id: 90, 68 => '0', 294 => '0', 293 => '0', 295 => '0'}, plan.item_old)
      assert_equal({68 => '1000', 293 => '0', 295 => '0'}, plan.item_new)
      assert_equal({status_id: 91, 293 => '0', 294 => '0'}, plan.company_old(company))
      assert_empty plan.company_new(company)
    end

    def test_case_2_changes_are_isolated_from_cases_1_3_4_5
      assert_equal({status_id: 90, 68 => '0', 293 => '0'}, plan.item_old)
      assert_equal({status_id: 90, 68 => '0', 294 => '0', 293 => '0', 239 => '0', 295 => '0'}, plan(co(20, [i(30)])).item_old)
      assert_equal({status_id: 90, 68 => '20', 294 => '20', 239 => '20', 293 => '0', 295 => '0'}, plan(co(20, [i(30, 8)])).item_old)
      assert_equal({status_id: 90, 68 => '20', 294 => '20', 239 => '20', 293 => '0', 295 => '0'}, plan(co(20, [i(30), i(31, 8)])).item_old)
    end

    def test_case_3_multiple_open_payments_across_companies
      p = plan(co(20, [i(30), i(31)]), co(21, [i(32)]))
      assert_equal :open_only, p.scenario
      assert p.move?(p.companies[0][:payments][0])
      assert_equal({}, p.company_new(p.companies[0]))
      assert_equal({status_id: 91, 294 => '0', 239 => '0', 293 => '0'}, p.company_old(p.companies[0]))
      assert_equal({status_id: 90, 68 => '0', 294 => '0', 293 => '0', 239 => '0', 295 => '0'}, p.item_old)
      assert_equal({68 => '80', 295 => '0'}, p.item_new)
    end

    def test_case_three_exact_reserve_award_savings_and_unpaid_without_touching_other_values
      original = i(10, 6, budget: '60000', award: '1000', paid: '0', unpaid: '1000', raised: '0')
      original[:cf][295] = '59000'
      company = {issue: i(20, 5, budget: '1000', award: '1000', paid: '0', unpaid: '1000', raised: '0'),
                 payments: [i(30, 1)]}
      p = Planner.new(item: original, companies: [company], closed_ids: [8], options: OPT)
      assert_equal :open_only, p.scenario
      assert_equal({status_id: 90, 68 => '0', 294 => '0', 293 => '0', 239 => '0', 295 => '0'}, p.item_old)
      assert_equal({68 => '1000', 295 => '0'}, p.item_new)
      assert_equal({status_id: 91, 294 => '0', 239 => '0', 293 => '0'}, p.company_old(company))
      assert_empty p.company_new(company)
      assert_empty p.payment_update(company, company[:payments][0])
      assert p.move?(company[:payments][0])
      assert_equal '59000', original[:cf][295], 'the original snapshot must not be mutated'
    end

    def test_case_three_mandatory_fields_override_custom_rules_only_in_case_three
      original = i(10, 6, budget: '60000', award: '1000', paid: '0', unpaid: '1000', raised: '0')
      company = {issue: i(20, 5), payments: [i(30, 1)]}
      rules = {'open_only' => {'old' => {'68' => 'same', '294' => 'same', '293' => 'same', '239' => 'same', '295' => 'same'},
                              'new' => {'68' => 'same', '295' => 'same'}}}
      original[:cf][295] = '59000'
      p = Planner.new(item: original, companies: [company], closed_ids: [8], options: OPT.merge(item_financial_rules: rules))
      assert_equal '0', p.item_old[68]
      assert_equal '0', p.item_old[294]
      assert_equal '0', p.item_old[293]
      assert_equal '0', p.item_old[239]
      assert_equal '0', p.item_old[295]
      assert_equal '1000', p.item_new[68]
      assert_equal '0', p.item_new[295]
    end

    def test_case_4_closed_only_and_persistent_payments
      p = plan(co(20, [i(30, 8), i(31, 8)]))
      assert_equal :closed_only, p.scenario
      assert_equal({status_id: 90, 68 => '20', 294 => '20', 239 => '20', 293 => '0', 295 => '0'}, p.item_old)
      assert_equal({294 => '60', 68 => '60', 293 => '60', 239 => '0', 292 => '0', 295 => '0'}, p.item_new)
      assert_equal({294 => '60', 293 => '60', 239 => '0', 292 => '0'}, p.company_new(p.companies[0]))
      assert_equal({status_id: 92, 293 => '0', 294 => '20', 239 => '20', 295 => '0'}, p.company_old(p.companies[0]))
      refute p.move?(p.companies[0][:payments][0])
      assert_empty p.payment_update(p.companies[0], p.companies[0][:payments][0])
    end

    def test_case_4_multiple_companies_closed_payments_use_original_paid_amount
      original = i(10, 6, budget: '60000', award: '1000', paid: '500', unpaid: '150', raised: '900')
      original[:cf][295] = '59000'
      first = { issue: i(20, 5, budget: '1300', award: '800', paid: '275.75', unpaid: '125', raised: '300'),
                payments: [i(30, 8, award: '999'), i(31, 8, award: '999')] }
      second = { issue: i(21, 5, budget: '300', award: '300', paid: '17.30', unpaid: '25', raised: '100'),
                 payments: [i(32, 8, award: '300')] }
      p = Planner.new(item: original, companies: [first, second], closed_ids: [8], options: OPT)
      assert_equal :closed_only, p.scenario
      assert_equal({status_id: 90, 68 => '293.05', 294 => '293.05', 239 => '293.05', 293 => '0', 295 => '0'}, p.item_old)
      assert_equal({294 => '150', 68 => '150', 293 => '150', 239 => '0', 292 => '0', 295 => '0'}, p.item_new)
      assert_equal({status_id: 92, 293 => '0', 294 => '275.75', 239 => '275.75', 295 => '0'}, p.company_old(first))
      assert_equal({status_id: 92, 293 => '0', 294 => '17.3', 239 => '17.3', 295 => '0'}, p.company_old(second))
      assert_equal({294 => '125', 293 => '125', 239 => '0', 292 => '0'}, p.company_new(first))
      assert_equal({294 => '25', 293 => '25', 239 => '0', 292 => '0'}, p.company_new(second))
      assert_empty p.payment_update(first, first[:payments].first)
      assert_empty p.payment_update(first, first[:payments].last)
      assert_empty p.payment_update(second, second[:payments].first)
      assert p.companies.all? { |c| c[:payments].all? { |payment| !p.move?(payment) } }
      refute p.company_old(first).key?(292), 'case 4 must never update paid #292 on the old company'
      refute p.company_old(second).key?(292), 'each old company keeps its original paid amount'
      assert_equal '275.75', first[:issue][:cf][292], 'pre-migration paid snapshot must be retained'
      assert_equal '17.30', second[:issue][:cf][292]
    end

    def test_case_4_requested_values_override_conflicting_admin_rules_only_for_case_four
      original = i(10, 6, budget: '100', award: '80', paid: '20', unpaid: '60')
      original[:cf][295] = '40'
      company = { issue: i(20, 5, paid: '20', unpaid: '60'), payments: [i(30, 8)] }
      rules = {'closed_only' => {'old' => {'295' => 'same'},
                                 'new' => {'68' => 'same', '294' => 'same',
                                           '239' => 'same', '292' => 'same', '295' => 'same'}}}
      p = Planner.new(item: original, companies: [company], closed_ids: [8],
                      options: OPT.merge(item_financial_rules: rules))
      assert_equal({status_id: 90, 68 => '20', 294 => '20', 239 => '20', 293 => '0', 295 => '0'}, p.item_old)
      assert_equal({294 => '60', 68 => '60', 293 => '60', 239 => '0', 292 => '0', 295 => '0'}, p.item_new)
    end

    def test_case_four_three_company_categories_and_precise_totals
      original = i(10, 6, budget: '9999', award: '900', paid: '0', unpaid: '900')
      partial = {issue: i(20, 5, award: '1000', paid: '550', unpaid: '450'), payments: [i(30, 8)]}
      no_payments = {issue: i(21, 5, award: '135', paid: '0', unpaid: '135'), payments: []}
      finished = {issue: i(22, 92, award: '10000', paid: '10000', unpaid: '0'), payments: [i(32, 8)]}
      zero_unpaid = {issue: i(23, 5, award: '444', paid: '444', unpaid: '0'), payments: [i(33, 8)]}
      p = Planner.new(item: original, companies: [partial, no_payments, finished, zero_unpaid], closed_ids: [8], options: OPT)
      assert_equal :closed_only, p.scenario
      assert_equal [20, 21], p.case_four_companies.map { |x| x[:issue][:id] }
      assert_equal '550', p.item_old[68]
      assert_equal '550', p.item_old[294]
      assert_equal '550', p.item_old[239]
      assert_equal '0', p.item_old[293]
      assert_equal '0', p.item_old[295]
      assert_equal '585', p.item_new[68]
      assert_equal '585', p.item_new[294]
      assert_equal '585', p.item_new[293]
      assert_equal '0', p.item_new[239]
      assert_equal '0', p.item_new[292]
      assert_equal '0', p.item_new[295]
      assert_equal({294 => '450', 293 => '450', 239 => '0', 292 => '0'}, p.company_new(partial))
      assert_equal({294 => '135', 293 => '135', 239 => '0', 292 => '0'}, p.company_new(no_payments))
      assert_equal({status_id: 91, 239 => '0', 292 => '0', 294 => '0', 293 => '0', 295 => '0'}, p.company_old(no_payments))
      assert_raises(Error) { p.company_new(finished) }
      assert_raises(Error) { p.company_old(finished) }
      assert_empty p.payment_update(partial, partial[:payments].first)
      refute p.move?(partial[:payments].first)
    end

    def test_case_four_stays_four_when_only_no_payment_companies_remain
      closed = {issue: i(20, 92, paid: 80, unpaid: 0), payments: [i(30, 8)]}
      no_payment = {issue: i(21, 5, award: 125, paid: 0, unpaid: 125), payments: []}
      initial = plan(closed, no_payment)
      assert_equal :closed_only, initial.scenario
      selected = initial.case_four_companies
      assert_equal [21], selected.map { |c| c[:issue][:id] }
      after_selection = Planner.new(item: initial.item, companies: selected,
                                    closed_ids: [8], options: OPT, scenario: initial.scenario)
      assert_equal :closed_only, after_selection.scenario
      assert_equal '125', after_selection.item_new[68]
      assert_equal '125', after_selection.item_new[294]
      assert_equal '125', after_selection.item_new[293]
      assert_equal '0', after_selection.item_old[68]
    end

    def test_case_5_mixed_in_one_company
      p = plan(co(20, [i(30, 8), i(31, 2, raised: 7), i(32, 2, raised: 11)]))
      assert_equal :mixed, p.scenario
      assert_equal({68 => '60', 294 => '60', 239 => '18', 292 => '0', 293 => '60', 295 => '0'}, p.item_new)
      assert_equal({294 => '60', 293 => '60', 239 => '18', 292 => '0'}, p.company_new(p.companies[0]))
      assert_equal({status_id: 91, 239 => '20', 294 => '20', 293 => '0'}, p.company_old(p.companies[0]))
      assert_equal({294 => '60', 292 => '0', 293 => '60'}, p.payment_update(p.companies[0], p.companies[0][:payments][1]))
      assert_empty p.payment_update(p.companies[0], p.companies[0][:payments][0])
    end

    def test_case_5_mixed_distributed_across_companies
      p = plan(co(20, [i(30, 8)]), co(21, [i(31, 1)]), co(22))
      assert_equal :mixed, p.scenario
      assert_equal({68 => '200', 294 => '200', 239 => '30', 292 => '0', 293 => '200', 295 => '0'}, p.item_new)
      assert_equal 1, p.totals[:open_payments]
      assert_equal 1, p.totals[:closed_payments]
      assert_equal '0', p.company_new(p.companies[0])[239]
    end

    def test_decimal_precision_and_invalid_values
      company = {issue: i(20, 5, unpaid: '0.333333333333'), payments: [i(30, 1, raised: '0.100000000001'), i(31, 8)]}
      p = plan(company)
      assert_equal '0.100000000001', p.company_new(company)[239]
      assert_equal '60', p.company_new(company)[294]
      company[:issue][:cf][294] = 'غير رقم'
      assert_raises(Error) { p.company_new(company) }
    end
  end
end


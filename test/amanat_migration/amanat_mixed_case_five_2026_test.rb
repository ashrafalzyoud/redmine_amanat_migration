# frozen_string_literal: true
require 'minitest/autorun'
require_relative '../../lib/redmine_amanat_migration/planner'
module RedmineAmanatMigration
  class Error < StandardError; end unless const_defined?(:Error)
  class MixedCaseFive2026Test < Minitest::Test
    OPT = {item_migrated_status_id: 90, company_migrated_status_id: 91,
           company_fully_paid_status_id: 92, savings_field_id: 295}.freeze

    def issue(id, status: 5, award: 100, paid: 0, unpaid: 100, raised: 0)
      {id: id, status_id: status, cf: {68 => award.to_s, 294 => award.to_s,
       292 => paid.to_s, 293 => unpaid.to_s, 239 => raised.to_s, 295 => '9'}}
    end

    def company(id, payments: [], **values)
      {issue: issue(id, **values), payments: payments}
    end

    def plan(*companies)
      Planner.new(item: issue(10, award: 500, paid: 150, unpaid: 350), companies: companies,
        closed_ids: [8], options: OPT)
    end

    def mixed_company
      company(20, award: 250, paid: 70, unpaid: 180,
        payments: [issue(30, status: 8, award: 40, paid: 40, unpaid: 0),
                   issue(31, status: 1, award: 100, raised: 12, unpaid: 88),
                   issue(32, status: 1, award: 100, raised: 8, unpaid: 92)])
    end

    def test_pattern_one_one_or_multiple_companies_mixed_open_closed_payments
      a = mixed_company
      p = plan(a)
      assert_equal :mixed, p.scenario
      assert_equal({294=>'210', 293=>'210', 239=>'20', 292=>'0'}, p.company_new(a))
      assert_equal({294=>'210',292=>'0',293=>'210'}, p.payment_update(a, a[:payments][1]))
      assert_equal({294=>'210',292=>'0',293=>'210'}, p.payment_update(a, a[:payments][2]))
      assert_empty p.payment_update(a,a[:payments][0])
      refute p.move?(a[:payments][0])
      assert p.move?(a[:payments][1])
      assert_equal({status_id:91, 239=>'70', 294=>'70', 293=>'0'}, p.company_old(a))
      assert_equal({status_id:90, 68=>'150', 294=>'150', 239=>'150',293=>'0',295=>'0'}, p.item_old)
      assert_equal({68=>'210',294=>'210',239=>'20',292=>'0',293=>'210',295=>'0'}, p.item_new)
    end

    def test_pattern_two_company_with_only_closed_payments_and_residual
      a = mixed_company
      b = company(21, award: 120, paid: 80, unpaid: 40,
        payments: [issue(33, status: 8, paid: 80, unpaid: 0)])
      p = plan(a,b)
      assert p.mixed_company_eligible?(b)
      assert_equal({294=>'40',293=>'40',239=>'0',292=>'0'}, p.company_new(b))
      assert_equal({status_id:91,239=>'80',294=>'80',293=>'0'},p.company_old(b))
      assert_empty p.payment_update(b,b[:payments][0])
      assert_equal({68=>'250',294=>'250',239=>'20',292=>'0',293=>'250',295=>'0'},p.item_new)
    end

    def test_pattern_three_fully_closed_company_is_skipped
      a = mixed_company
      b = company(22,status:92,award:100,paid:100,unpaid:0,
        payments:[issue(35,status:8,paid:100,unpaid:0)])
      c = company(23,status:5,award:100,paid:100,unpaid:0,
        payments:[issue(36,status:8,paid:100,unpaid:0)])
      probe = plan(a,b,c)
      refute probe.mixed_company_eligible?(b)
      refute probe.mixed_company_eligible?(c)
      eligible = probe.companies.select { |co| probe.mixed_company_eligible?(co) }
      p = Planner.new(item: probe.item, companies: eligible, closed_ids: [8], options: OPT, scenario: :mixed)
      assert_equal [20], eligible.map { |co| co[:issue][:id] }
      assert_equal '210', p.item_new[68]
    end

    def test_pattern_four_company_only_open_payments
      a = mixed_company
      b = company(24,award:80,paid:0,unpaid:65,
        payments:[issue(37,status:1,raised:9),issue(38,status:1,raised:11)])
      p = plan(a,b)
      assert_equal({294=>'65',293=>'65',239=>'20',292=>'0'},p.company_new(b))
      assert_equal({status_id:91,294=>'0',239=>'0',292=>'0',293=>'0'},p.company_old(b))
      assert_equal({294=>'80',292=>'0',293=>'80'},p.payment_update(b,b[:payments][0]))
      assert_equal({68=>'275',294=>'275',239=>'40',292=>'0',293=>'275',295=>'0'},p.item_new)
    end

    def test_pattern_five_company_without_any_payments_is_cloned_exactly
      a = mixed_company
      b = company(25,award:125,paid:0,unpaid:125)
      p = plan(a,b)
      assert_empty p.company_new(b)
      assert_equal({status_id:91,294=>'0',239=>'0',292=>'0',293=>'0'},p.company_old(b))
      assert_equal({68=>'335',294=>'335',239=>'20',292=>'0',293=>'335',295=>'0'},p.item_new)
    end

    def test_negative_residual_after_closed_payments_is_refused
      a = mixed_company
      a[:payments].first[:cf][292] = '9999'
      assert_raises(Error) { plan(a).company_new(a) }
    end
  end
end


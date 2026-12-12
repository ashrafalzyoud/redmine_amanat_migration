# frozen_string_literal: true

require_relative 'test_helper'
require 'bigdecimal'
require 'bigdecimal/util'

# Delete / move / status-change paths: after a payment, company or item leaves a
# branch, rebuild_previous_membership must recompute the OLD branch bottom-up
# (company -> settlement item -> tender -> position 184 -> reserve 212) from what
# is left. An in-memory issue tree replaces the database; SQL sums are checked in
# Redmine itself (see docs/STAGING_TEST_SCRIPTS_AR.md).
class MembershipRebuildTest < Minitest::Test
  R = RedmineMyRules::Services::TenderFinancialRefresh
  CVS = RedmineMyRules::Services::CustomValueSum
  FPC = RedmineMyRules::Services::FinancialPositionCalculator
  C = RedmineMyRules::Configuration

  PAYMENT = C.tender_tracker_id(:payment)
  COMPANY = C.tender_tracker_id(:company)
  ITEM = C.tender_tracker_ids(:settlement).first
  POSITION = C.id(:trackers, :tender_financial_position)
  RESERVE = C.id(:trackers, :tender_annual_reserve)
  PAID_STATUS = C.id(:statuses, :paid)
  OPEN_STATUS = PAID_STATUS + 1

  def self.field(role) = C.tender_field_id(role)

  # id => { tracker:, parent:, status:, values: { field_id => BigDecimal } }
  STORE = {}

  class Scope
    attr_reader :ids
    def initialize(ids); @ids = ids; end
    def reselect(*) = self
    def where(conditions)
      Scope.new(@ids.select do |id|
        row = STORE.fetch(id)
        conditions.all? do |key, wanted|
          actual = { tracker_id: row[:tracker], status_id: row[:status], parent_id: row[:parent] }.fetch(key)
          Array(wanted).include?(actual)
        end
      end)
    end
  end

  class FakeIssue
    attr_reader :id
    def initialize(id); @id = id; end
    def row = STORE.fetch(@id)
    def tracker_id = row[:tracker]
    def parent_id = row[:parent]
    def custom_field_value(field_id) = (row[:values][field_id] || 0).to_s('F')
  end

  class FakeIssueClass
    def self.find_by(conditions)
      id = conditions[:id]
      row = STORE[id]
      return unless row
      return if conditions[:tracker_id] && conditions[:tracker_id] != row[:tracker]

      FakeIssue.new(id)
    end

    def self.where(conditions)
      Scope.new(STORE.keys).where(conditions)
    end
  end

  def setup
    reset_settings!
    @had_issue = Object.const_defined?(:Issue)
    Object.const_set(:Issue, FakeIssueClass) unless @had_issue
    @calculator_calls = []
    @saved_methods = { call: CVS.method(:call), call_many: CVS.method(:call_many),
                       fpc: FPC.method(:call), persist: R.method(:persist_issue_values) }
    CVS.define_singleton_method(:call) do |scope:, field_id:|
      scope.ids.sum(BigDecimal('0')) { |id| STORE.fetch(id)[:values][field_id] || BigDecimal('0') }
    end
    CVS.define_singleton_method(:call_many) do |scope:, field_ids:|
      Array(field_ids).uniq.to_h { |f| [f, scope.ids.sum(BigDecimal('0')) { |id| STORE.fetch(id)[:values][f] || BigDecimal('0') }] }
    end
    calls = @calculator_calls
    FPC.define_singleton_method(:call) { |issue, name, persist: false| calls << [issue.id, name, persist] }
    R.define_singleton_method(:persist_issue_values) do |issue_id, updates|
      updates.each { |field, value| STORE.fetch(issue_id)[:values][field] = BigDecimal(value.to_s) }
    end
    build_tree
  end

  def teardown
    CVS.define_singleton_method(:call, @saved_methods[:call])
    CVS.define_singleton_method(:call_many, @saved_methods[:call_many])
    FPC.define_singleton_method(:call, @saved_methods[:fpc])
    R.define_singleton_method(:persist_issue_values, @saved_methods[:persist])
    Object.send(:remove_const, :Issue) unless @had_issue
    STORE.clear
  end

  def d(value) = BigDecimal(value.to_s)

  def node(id, tracker, parent, status: OPEN_STATUS, **values)
    STORE[id] = { tracker: tracker, parent: parent, status: status,
                  values: values.transform_keys { |role| self.class.field(role) }.transform_values { |v| d(v) } }
  end

  def value(id, role) = STORE.fetch(id)[:values][self.class.field(role)] || d(0)

  # tender 5 -> item 10 (observed 400) -> companies 11 (100) and 12 (200)
  # company 11 -> payments 21 (paid 30) and 22 (paid 20); item 13 is a sibling item.
  def build_tree
    STORE.clear
    node(5, C.tender_tracker_ids(:item).first, nil)
    node(10, ITEM, 5, observed: 400, referral: 300, paid: 50, unpaid: 250, submitted: 50, savings: 100)
    node(13, ITEM, 5, observed: 50, referral: 50, paid: 0, unpaid: 50, submitted: 0, savings: 0)
    node(11, COMPANY, 10, referral: 100, paid: 50, unpaid: 50, submitted: 50)
    node(12, COMPANY, 10, referral: 200, paid: 0, unpaid: 200, submitted: 0)
    node(21, PAYMENT, 11, status: PAID_STATUS, paid: 30, submitted: 30)
    node(22, PAYMENT, 11, status: PAID_STATUS, paid: 20, submitted: 20)
    node(100, POSITION, nil)
    node(200, RESERVE, nil)
  end

  def context(tracker:, parent:, item: 10)
    { tracker: tracker, parent: parent, item: item, tender: 5, position: 100, reserve: 200 }
  end

  def test_deleted_payment_rebuilds_company_item_tender_position_and_reserve
    STORE.delete(22)
    R.rebuild_previous_membership(context(tracker: PAYMENT, parent: 11))

    assert_equal d(30), value(11, :paid)
    assert_equal d(70), value(11, :unpaid)
    assert_equal d(30), value(11, :submitted)
    assert_equal d(30), value(10, :paid)                 # item re-summed from its companies
    assert_equal d(300), value(10, :referral)
    assert_equal d(270), value(10, :unpaid)
    assert_equal d(100), value(10, :savings)             # observed 400 - referral 300
    assert_equal d(450), value(5, :observed)             # tender = items 10 + 13
    assert_equal d(350), value(5, :referral)
    assert_equal [[100, 'حساب الموقف المالي جديد 1', true], [200, 'حساب المخصص السنوي الاجمالي', true]], @calculator_calls
  end

  def test_the_branch_is_rebuilt_children_first
    STORE.delete(22)
    R.rebuild_previous_membership(context(tracker: PAYMENT, parent: 11))
    # The item can only be right if the company was already corrected.
    assert_equal value(11, :paid), value(10, :paid) - value(12, :paid)
  end

  def test_payment_leaving_paid_status_reduces_the_company_total
    STORE.fetch(22)[:status] = OPEN_STATUS               # reopened / un-paid
    R.rebuild_previous_membership(context(tracker: PAYMENT, parent: 11))

    assert_equal d(30), value(11, :paid)                 # only the paid payment counts
    assert_equal d(50), value(11, :submitted)            # submitted counts every payment
    assert_equal d(70), value(11, :unpaid)
  end

  def test_payment_moved_to_another_company_rebuilds_the_old_company
    STORE.fetch(22)[:parent] = 12                        # moved under company 12
    R.rebuild_previous_membership(context(tracker: PAYMENT, parent: 11))

    assert_equal d(30), value(11, :paid)
    assert_equal d(70), value(11, :unpaid)
  end

  def test_deleted_company_rebuilds_the_item_from_the_remaining_companies
    STORE.delete(12)
    R.rebuild_previous_membership(context(tracker: COMPANY, parent: 10))

    assert_equal d(100), value(10, :referral)
    assert_equal d(300), value(10, :savings)             # observed 400 - referral 100
    assert_equal d(50), value(10, :paid)
    assert_equal d(50), value(10, :unpaid)
    assert_equal d(150), value(5, :referral)
  end

  def test_deleting_the_last_company_zeroes_referral_and_savings
    STORE.delete(11)
    STORE.delete(12)
    STORE.delete(21)
    STORE.delete(22)
    R.rebuild_previous_membership(context(tracker: COMPANY, parent: 10))

    assert_equal d(0), value(10, :referral)
    assert_equal d(0), value(10, :savings)               # no referral: savings must not become +observed
    assert_equal d(0), value(10, :unpaid)
  end

  def test_missing_ancestors_are_skipped_without_error
    STORE.delete(5)
    STORE.delete(100)
    STORE.delete(200)
    assert_nil R.rebuild_previous_membership(context(tracker: COMPANY, parent: 10))
    assert_equal [], @calculator_calls
  end

  def test_no_context_means_nothing_to_rebuild
    assert_nil R.rebuild_previous_membership(nil)
    assert_equal [], @calculator_calls
  end
end

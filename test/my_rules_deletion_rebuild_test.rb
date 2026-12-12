# frozen_string_literal: true

require_relative 'test_helper'

# What runs after an issue is deleted or moved away from its branch:
#  - an advance, receipt or direct-purchase payment: its item is rebuilt, then
#    the position and the annual reserve;
#  - a financial position: its old annual reserve is recalculated;
#  - tender branches keep their existing old-branch rebuild (no :kind).
class DeletionRebuildTest < Minitest::Test
  R = RedmineMyRules::Services::TenderFinancialRefresh
  C = RedmineMyRules::Configuration
  Rec = Struct.new(:id, :tracker_id)

  class FakeIssueClass
    class << self
      attr_accessor :rows

      def find_by(id:, tracker_id: nil)
        row = rows[id]
        return nil unless row
        return nil if tracker_id && row.tracker_id != tracker_id

        row
      end
    end
  end

  def setup
    reset_settings!
    @had_issue = Object.const_defined?(:Issue)
    @old_issue = Object.const_get(:Issue) if @had_issue
    Object.send(:remove_const, :Issue) if @had_issue
    Object.const_set(:Issue, FakeIssueClass)
    @position_tracker = C.id(:trackers, :tender_financial_position)
    @reserve_tracker = C.id(:trackers, :tender_annual_reserve)
    FakeIssueClass.rows = { 1 => Rec.new(1, 999), 2 => Rec.new(2, @position_tracker), 3 => Rec.new(3, @reserve_tracker) }
    @calculated = []
    @rebuilt = []
    calc = RedmineMyRules::Services::FinancialPositionCalculator
    @orig_calc = calc.method(:call)
    calculated = @calculated
    calc.singleton_class.send(:define_method, :call) { |issue, name, **_opts| calculated << [issue.id, name] }
    rebuild = RedmineMyRules::Services::ItemRebuild
    @orig_rebuild = rebuild.method(:rebuild_family_values)
    rebuilt = @rebuilt
    rebuild.define_singleton_method(:rebuild_family_values) { |item, family| rebuilt << [item.id, family]; 1 }
  end

  def teardown
    Object.send(:remove_const, :Issue)
    Object.const_set(:Issue, @old_issue) if @had_issue
    RedmineMyRules::Services::FinancialPositionCalculator.singleton_class.send(:define_method, :call, @orig_calc)
    RedmineMyRules::Services::ItemRebuild.define_singleton_method(:rebuild_family_values, @orig_rebuild)
  end

  def test_a_deleted_position_recalculates_only_its_old_reserve
    R.rebuild_previous_membership({ kind: :position, reserve: 3 })
    assert_equal [3], @calculated.map(&:first)
    assert_empty @rebuilt
  end

  def test_a_deleted_family_branch_rebuilds_the_item_then_position_then_reserve
    R.rebuild_previous_membership({ kind: :family, family: 'advances', item: 1, position: 2, reserve: 3 })
    assert_equal [[1, 'advances']], @rebuilt
    assert_equal [2, 3], @calculated.map(&:first)
  end

  def test_a_family_branch_whose_item_is_gone_still_refreshes_position_and_reserve
    R.rebuild_previous_membership({ kind: :family, family: 'direct_purchase', item: 42, position: 2, reserve: 3 })
    assert_empty @rebuilt
    assert_equal [2, 3], @calculated.map(&:first)
  end

  def test_missing_or_wrong_tracker_rows_are_skipped
    R.rebuild_previous_membership({ kind: :family, family: 'advances', item: 1, position: 1, reserve: 2 })
    assert_empty @calculated, 'row 1 is not a position and row 2 is not a reserve'
  end

  def test_no_context_does_nothing
    assert_nil R.rebuild_previous_membership(nil)
    assert_empty @calculated
  end
end

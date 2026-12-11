# frozen_string_literal: true

require_relative 'test_helper'

# A change of budget key / financial class must be detected so the old branch
# (position and annual reserve) is rebuilt as well as the new one.
class BudgetKeyChangeTest < Minitest::Test
  D = RedmineMyRules::Services::FinancialDelta
  C = RedmineMyRules::Configuration

  Row = Struct.new(:value_was)

  class FakeIssue
    def initialize(persisted:, current:, was:)
      @persisted = persisted
      @current = current
      @was = was
    end

    def persisted?; @persisted; end
    def custom_value_for(id); @was.key?(id) ? Row.new(@was[id]) : nil; end
    def custom_field_value(id); @current[id]; end
  end

  def key; C.id(:fields, :tender_budget_key); end

  def test_unchanged_key_is_not_a_change
    issue = FakeIssue.new(persisted: true, current: { key => '1234' }, was: { key => '1234' })
    refute D.budget_key_changed?(issue)
  end

  def test_changed_key_is_detected
    issue = FakeIssue.new(persisted: true, current: { key => '1235' }, was: { key => '1234' })
    assert D.budget_key_changed?(issue)
  end

  def test_each_class_field_counts
    [536, 537, 539, 418].each do |field|
      issue = FakeIssue.new(persisted: true, current: { field => '2' }, was: { field => '1' })
      assert D.budget_key_changed?(issue), "field #{field}"
    end
  end

  def test_fields_missing_on_the_tracker_are_ignored
    issue = FakeIssue.new(persisted: true, current: { key => '9' }, was: {})
    refute D.budget_key_changed?(issue)
  end

  def test_new_records_never_need_a_previous_branch
    issue = FakeIssue.new(persisted: false, current: { key => '9' }, was: { key => '' })
    refute D.budget_key_changed?(issue)
  end
end

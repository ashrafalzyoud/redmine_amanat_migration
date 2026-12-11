# frozen_string_literal: true

require_relative 'test_helper'

class RollupChangeTest < Minitest::Test
  RC = RedmineMyRules::Services::RollupChange
  CF = Struct.new(:custom_field_id, :value, :value_was)

  FakeIssue = Struct.new(:new_record, :changed, :values) do
    def new_record?
      new_record
    end

    def custom_field_values
      values
    end
    %w[status_id parent_id tracker_id project_id priority_id done_ratio].each do |a|
      define_method("#{a}_changed?") { changed.include?(a) }
    end
  end

  def setup; reset_settings!; end

  def issue(new_record: false, changed: [], values: [])
    FakeIssue.new(new_record, changed, values)
  end

  def paid_field
    RedmineMyRules::Configuration.tender_field_id(:paid)
  end

  def test_new_issue_always_recalculates
    assert RC.needed?(issue(new_record: true))
  end

  def test_unchanged_update_is_skipped
    refute RC.needed?(issue(values: [CF.new(paid_field, '10', '10'), CF.new(99_999, 'a', 'b')]))
  end

  def test_changed_watched_amount_recalculates
    assert RC.needed?(issue(values: [CF.new(paid_field, '12', '10')]))
  end

  def test_unrelated_field_change_is_skipped
    refute RC.needed?(issue(values: [CF.new(99_999, 'new', 'old')]))
  end

  %w[status_id parent_id tracker_id project_id priority_id done_ratio].each do |attr|
    define_method("test_#{attr}_change_recalculates") { assert RC.needed?(issue(changed: [attr])) }
  end

  def test_setting_off_always_recalculates
    Setting.plugin_redmine_my_rules = { 'skip_unchanged_rollups' => '0' }
    assert RC.needed?(issue(values: [CF.new(paid_field, '10', '10')]))
  end

  def test_unknown_state_is_fail_safe
    broken = Object.new
    assert RC.needed?(broken)
    assert RC.needed?(issue(values: [Struct.new(:custom_field_id, :value).new(paid_field, '1')]))
  end
end

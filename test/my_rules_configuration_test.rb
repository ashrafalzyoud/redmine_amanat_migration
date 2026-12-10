# frozen_string_literal: true

require_relative 'test_helper'

class ConfigurationTest < Minitest::Test
  C = RedmineMyRules::Configuration

  def setup; reset_settings!; end

  def test_defaults_when_nothing_saved
    assert_equal 126, C.tender_tracker_id(:company)
    assert_equal 128, C.tender_tracker_id(:payment)
    assert_equal 68, C.tender_field_id(:observed)
    assert_includes C.tender_tracker_ids(:settlement), 241
  end

  def test_saved_values_override_and_are_picked_up_after_a_settings_write
    assert_equal 126, C.tender_tracker_id(:company)
    Setting.plugin_redmine_my_rules = { 'tender_company_tracker_id' => '999', 'tender_settlement_tracker_ids' => %w[5 6 0] }
    assert_equal 999, C.tender_tracker_id(:company)
    assert_equal [5, 6], C.tender_tracker_ids(:settlement)
  end

  def test_memo_reuses_the_same_array_until_settings_change
    first = C.tender_tracker_ids(:settlement)
    assert_same first, C.tender_tracker_ids(:settlement)
    Setting.plugin_redmine_my_rules = { 'tender_settlement_tracker_ids' => ['7'] }
    refute_same first, C.tender_tracker_ids(:settlement)
  end

  def test_cached_arrays_are_frozen_so_callers_cannot_corrupt_them
    assert_predicate C.tender_tracker_ids(:trust), :frozen?
  end

  def test_skip_unchanged_rollups_defaults_on_and_can_be_turned_off
    assert C.skip_unchanged_rollups?
    Setting.plugin_redmine_my_rules = { 'skip_unchanged_rollups' => '0' }
    refute C.skip_unchanged_rollups?
    Setting.plugin_redmine_my_rules = { 'skip_unchanged_rollups' => '1' }
    assert C.skip_unchanged_rollups?
  end
end

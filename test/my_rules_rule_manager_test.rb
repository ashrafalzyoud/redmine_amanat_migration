# frozen_string_literal: true

require_relative 'test_helper'

# Standalone checks for rule analysis (conflicts, map, filters) and settings
# transfer (export/import/copy/compare/history/order/triggers).
class RuleManagerTest < Minitest::Test
  A = RedmineMyRules::Services::RuleAnalysis
  T = RedmineMyRules::Services::RuleSettingsTransfer
  VALID = %w[k1 k2 k3].freeze

  SOURCES = {
    'a' => "if [5, 6].include?(@issue.tracker_id)\nx = custom_field_value(10)\nself.custom_field_values = { 66=> 1, 67 => 2 }\nend",
    'b' => "if [6].include?(@issue.tracker_id)\nself.custom_field_values = { 66=> 3 }\ny = custom_field_value(66)\nend",
    'c' => "if [99].include?(@issue.tracker_id)\nself.custom_field_values = { 66=> 3 }\nend",
    'd' => "z = custom_value_for(67).value\nself.custom_field_value(10) = 4"
  }.freeze

  def manifest
    [
      { 'key' => 'k1', 'name' => 'A', 'position' => 1, 'sequence' => 1, 'events' => { 'before_save' => 'a' } },
      { 'key' => 'k2', 'name' => 'B', 'position' => 2, 'sequence' => 1, 'events' => { 'before_save' => 'b' } },
      { 'key' => 'k3', 'name' => 'C', 'position' => 3, 'sequence' => 1, 'events' => { 'before_save' => 'c' } }
    ]
  end

  def infos
    A.infos(manifest, read_source: ->(path) { SOURCES.fetch(path) })
  end

  def test_scan_reads_writes_and_trackers
    info = A.scan(SOURCES['a'])
    assert_equal [10], info[:reads]
    assert_equal [66, 67], info[:writes]
    assert_equal [5, 6], info[:trackers]
  end

  def test_single_field_assignment_is_a_write_not_a_read
    info = A.scan(SOURCES['d'])
    assert_equal [10], info[:writes]
    assert_equal [67], info[:reads]
  end

  def test_write_write_conflict_needs_overlapping_trackers
    result = A.conflicts(infos)
    pairs = result.map { |c| [c[:first], c[:second]] }
    assert_includes pairs, %w[A B], 'both write 66 and share tracker 6'
    refute_includes pairs, %w[A C], 'tracker sets are disjoint, so no real conflict'
    refute_includes pairs, %w[B C]
    assert_equal [66], result.find { |c| c[:first] == 'A' }[:write_write]
  end

  def test_stale_read_is_flagged_only_for_earlier_reader
    first = A::Info.new(key: 'x', name: 'X', event: 'before_save', reads: [5], writes: [], trackers: [])
    second = A::Info.new(key: 'y', name: 'Y', event: 'before_save', reads: [], writes: [5], trackers: [])
    assert_equal [5], A.conflicts([first, second]).first[:stale_read]
    assert_empty A.conflicts([second, first]).select { |c| c[:stale_read].any? }
  end

  def test_filter_and_relationship_map
    assert_equal ['B'], A.filter(infos, field: 66, tracker: 6, text: 'B').map(&:name)
    assert_equal %w[A B], A.filter(infos, tracker: 6).map(&:name)
    map = A.relationship_map(infos)
    assert_equal %w[A B C], map[:fields][66][:writers]
    assert_equal ['B'], map[:fields][66][:readers]
    assert_equal %w[A B], map[:trackers][6]
  end

  def base
    { 'project_rules' => { '1' => %w[k1 k2], '2' => %w[k1] } }
  end

  def test_export_import_round_trip_drops_unknown_keys
    json = T.export(base, valid_keys: VALID)
    fresh = T.import({}, json, valid_keys: VALID)
    assert_equal base['project_rules'], fresh.data['project_rules']
    tampered = JSON.parse(json).merge('project_rules' => { '3' => %w[k1 bogus] }).to_json
    result = T.import(base, tampered, valid_keys: VALID)
    assert_equal %w[k1], result.data['project_rules']['3']
    assert_equal %w[bogus], result.ignored
    assert_equal 3, result.data['project_rules'].size, 'merge keeps existing projects'
    replaced = T.import(base, tampered, valid_keys: VALID, mode: :replace)
    assert_equal ['3'], replaced.data['project_rules'].keys
  end

  def test_import_rejects_foreign_or_bad_files
    assert_raises(ArgumentError) { T.import({}, '{"x":1}', valid_keys: VALID) }
    assert_raises(ArgumentError) { T.import({}, 'not json', valid_keys: VALID) }
    bad = { 'format' => T::FORMAT, 'version' => 1, 'project_rules' => { 'x; DROP' => [] } }.to_json
    assert_raises(ArgumentError) { T.import({}, bad, valid_keys: VALID) }
    newer = { 'format' => T::FORMAT, 'version' => 99, 'project_rules' => {} }.to_json
    assert_raises(ArgumentError) { T.import({}, newer, valid_keys: VALID) }
  end

  def test_copy_records_history_and_does_not_mutate_input
    original = T.deep_copy(base)
    result = T.copy(base, from: 1, to: [2, 3], user_id: 9, valid_keys: VALID)
    assert_equal original, base
    assert_equal %w[k1 k2], result['project_rules']['2']
    assert_equal %w[k1 k2], result['project_rules']['3']
    assert_equal %w[k1], T.history(result, 2).first['keys']
    assert_equal 9, T.history(result, 2).first['user_id']
    assert_raises(ArgumentError) { T.copy(base, from: 7, to: [1]) }
  end

  def test_compare
    diff = T.compare(%w[k1 k2], %w[k1 k3])
    assert_equal %w[k2], diff[:only_a]
    assert_equal %w[k3], diff[:only_b]
    assert_equal %w[k1], diff[:common]
  end

  def test_rollback_restores_and_is_itself_undoable
    data = T.deep_copy(base)
    T.record_history(data, 1, %w[k3])
    data['project_rules']['1'] = %w[k3]
    back = T.rollback(data, 1, 0)
    assert_equal %w[k1 k2], back['project_rules']['1']
    assert_equal 2, T.history(back, 1).size
    again = T.rollback(back, 1, 0)
    assert_equal %w[k3], again['project_rules']['1']
    assert_raises(ArgumentError) { T.rollback(data, 1, 5) }
  end

  def test_rollback_to_default_selection_removes_explicit_entry
    data = { 'project_rules' => {} }
    T.record_history(data, 4, %w[k1])
    data['project_rules']['4'] = %w[k1]
    back = T.rollback(data, 4, 0)
    refute back['project_rules'].key?('4')
  end

  def test_history_is_capped
    data = {}
    (T::HISTORY_LIMIT + 5).times { |i| T.record_history(data, 1, ["k#{i}"]) }
    assert_equal T::HISTORY_LIMIT, T.history(data, 1).size
  end

  def test_order_and_trigger_are_sanitized
    data = T.set_order({}, { 'k2' => '1', 'zz' => 5, 'k1' => 'abc' }, valid_keys: VALID)
    assert_equal({ 'k2' => 1 }, data['rule_order'])
    data = T.set_trigger(data, 'k1', ['66', 0, '67', '66'], valid_keys: VALID)
    assert_equal [66, 67], data['rule_options']['k1']['only_when_fields_change']
    data = T.set_trigger(data, 'k1', [], valid_keys: VALID)
    refute data['rule_options'].key?('k1')
    assert_raises(ArgumentError) { T.set_trigger(data, 'nope', [1], valid_keys: VALID) }
  end
end

# Runner integration: execution-order override and field triggers.
class RuleRunnerOptionsTest < Minitest::Test
  R = RedmineMyRules::WorkflowRunner
  P = RedmineMyRules::ProjectRuleSettings

  Val = Struct.new(:value, :value_was)

  class FakeIssue
    def initialize(new_record:, values:); @new = new_record; @values = values; end
    def new_record?; @new; end
    def custom_value_for(id); @values[id]; end
  end

  def setup
    reset_settings!
    P.instance_variable_set(:@legacy_data_migration_checked, nil)
    P.instance_variable_set(:@keys_source, nil)
  end

  def rules
    [{ 'key' => 'a' }, { 'key' => 'b' }, { 'key' => 'c' }]
  end

  def test_order_unchanged_without_overrides
    assert_equal %w[a b c], R.ordered_rules(rules).map { |w| w['key'] }
  end

  def test_order_override_moves_rule_and_keeps_ties_stable
    P.replace_data('rule_order' => { 'c' => -1 })
    assert_equal %w[c a b], R.ordered_rules(rules).map { |w| w['key'] }
    P.replace_data('rule_order' => { 'a' => 5 })
    assert_equal %w[b c a], R.ordered_rules(rules).map { |w| w['key'] }
  end

  def test_trigger_requires_a_changed_field_on_before_save_of_existing_issue
    P.replace_data('rule_options' => { 'a' => { 'only_when_fields_change' => [66] } })
    wf = { 'key' => 'a' }
    unchanged = FakeIssue.new(new_record: false, values: { 66 => Val.new('1', '1') })
    changed = FakeIssue.new(new_record: false, values: { 66 => Val.new('2', '1') })
    refute R.trigger_fields_changed?(wf, unchanged, 'before_save')
    assert R.trigger_fields_changed?(wf, changed, 'before_save')
  end

  def test_trigger_never_skips_new_records_after_save_or_unconfigured_rules
    P.replace_data('rule_options' => { 'a' => { 'only_when_fields_change' => [66] } })
    wf = { 'key' => 'a' }
    unchanged = FakeIssue.new(new_record: false, values: { 66 => Val.new('1', '1') })
    assert R.trigger_fields_changed?(wf, FakeIssue.new(new_record: true, values: {}), 'before_save')
    assert R.trigger_fields_changed?(wf, unchanged, 'after_save')
    assert R.trigger_fields_changed?({ 'key' => 'other' }, unchanged, 'before_save')
    assert R.trigger_fields_changed?(wf, Object.new, 'before_save')
  end
end

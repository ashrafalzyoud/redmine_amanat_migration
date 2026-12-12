# frozen_string_literal: true

require_relative 'test_helper'

class ManifestTest < Minitest::Test
  R = RedmineMyRules::WorkflowRunner

  def silence
    old = $VERBOSE
    $VERBOSE = nil
    yield
  ensure
    $VERBOSE = old
  end

  def test_manifest_has_53_workflows_with_unique_keys
    assert_equal 53, R::MANIFEST.size
    keys = R::MANIFEST.map { |w| w.fetch('key') }
    assert_equal keys.uniq.size, keys.size
  end

  def test_topic_folders_and_legacy_setting_keys
    R::MANIFEST.each do |workflow|
      workflow.fetch('events').each do |event, path|
        assert_equal "workflows/#{workflow.fetch('topic')}/#{event}", File.dirname(path)
        setting_path = RedmineMyRules::ProjectRuleSettings::ASSIGNMENT_KEYS.include?(workflow.fetch('key')) ? workflow.fetch('events').fetch('before_save') : path
        assert_equal "workflows/#{File.basename(setting_path)}", R.settings_path(path)
        assert_includes R::EVENT_INDEX.fetch([workflow.fetch('observable'), event]), workflow
      end
    end
  end

  def test_procurement_cancellation_zeros_only_the_six_fields_on_transition
    rules = R::MANIFEST.select { |workflow| workflow.fetch('topic') == 'procurement' }
    assert_equal 6, rules.size
    refute R::MANIFEST.any? { |workflow| workflow.fetch('key').start_with?('150_') }
    rule = rules.find { |workflow| workflow.fetch('key') == '044_procurement_cancellation' }
    path = File.join(PLUGIN_ROOT, rule.fetch('events').fetch('before_save'))
    issue_type = Struct.new(:tracker_id, :status_id, :will_save_change_to_status_id?, :custom_field_values)
    [[121, 22, true], [121, 22, false], [121, 88, true], [128, 22, true]].each_with_index do |attrs, index|
      issue = issue_type.new(*attrs)
      R.send(:execute_script, issue, File.read(path, encoding: 'UTF-8'), path)
      if index.zero?
        assert_equal [68, 239, 292, 293, 294, 295].sort.to_h { |id| [id, 0] }, issue.custom_field_values
      else
        assert_nil issue.custom_field_values
      end
    end
  end

  def test_source_override_is_used_only_for_the_selected_event
    paths = R::MANIFEST.find { |workflow| workflow.fetch('key') == '018_85c4d3e2' }.fetch('events')
    overrides = { paths.fetch('after_save') => 'self.assigned_to_id = 1' }
    assert_equal 'self.assigned_to_id = 1', R.effective_source(paths.fetch('after_save'), overrides: overrides)
    assert_equal File.read(File.join(PLUGIN_ROOT, paths.fetch('before_save'))), R.effective_source(paths.fetch('before_save'), overrides: overrides)
  end

  def test_every_script_exists_and_compiles
    R::MANIFEST.each do |workflow|
      workflow.fetch('events', {}).each_value do |relative|
        path = File.join(PLUGIN_ROOT, relative)
        assert File.exist?(path), "missing #{relative}"
        silence { RubyVM::InstructionSequence.compile(File.read(path, encoding: "UTF-8"), path) }
      end
    end
  end

  def test_script_level_return_does_not_leave_the_runner
    obj = Object.new
    result = R.send(:execute_script, obj, "return :early\n:never", 'x.rb')
    assert_equal :early, result
  end

  # Regression: a %w[] list once split names on spaces, so no rollup ever ran.
  def test_rollup_names_match_manifest_names_exactly
    names = R::MANIFEST.map { |w| w['name'] }
    assert_equal 10, R::ROLLUP_WORKFLOWS.size
    R::ROLLUP_WORKFLOWS.each { |n| assert_includes names, n }
  end

  def test_every_financial_rule_is_reachable_from_the_runner
    R::ROLLUP_WORKFLOWS.each do |name|
      assert(RedmineMyRules::Rules::Rollups::FinancialRollups::RULES.any? { |r| r[:workflow] == name }, name)
    end
  end
end

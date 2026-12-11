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

  def test_manifest_has_54_workflows_with_unique_keys
    assert_equal 54, R::MANIFEST.size
    keys = R::MANIFEST.map { |w| w.fetch('key') }
    assert_equal keys.uniq.size, keys.size
  end

  def test_topic_folders_and_legacy_setting_keys
    R::MANIFEST.each do |workflow|
      workflow.fetch('events').each do |event, path|
        assert_equal "workflows/#{workflow.fetch('topic')}/#{event}", File.dirname(path)
        assert_equal "workflows/#{File.basename(path)}", R.settings_path(path)
        assert_includes R::EVENT_INDEX.fetch([workflow.fetch('observable'), event]), workflow
      end
    end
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

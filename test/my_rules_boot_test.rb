# frozen_string_literal: true

require_relative 'test_helper'

class BootTest < Minitest::Test
  def test_after_initialize_never_raises_without_database
    Setting.table_available = false
    Rails.application.config.hooks.each(&:call)
  ensure
    Setting.table_available = true
  end

  def test_version_is_consistent_everywhere
    # BUILD_VERSION stamps the rules engine; init.rb carries the plugin version
    # (for example 0.14.0.beta5), so only its shape is checked here.
    assert_match(/^\s*version '\d+\.\d+\.\d+(\.beta\d+|-beta)?'/, File.read(File.join(PLUGIN_ROOT, 'init.rb')))
    assert_equal RedmineMyRules::BUILD_VERSION, RedmineMyRules::Services::TenderFinancialRefresh::BUILD_VERSION
  end

  def test_no_info_level_logging_inside_hot_paths
    %w[services/tender_financial_refresh.rb services/project_assignee_router.rb patches/workflow_patch.rb].each do |file|
      src = File.read(File.join(PLUGIN_ROOT, 'lib/redmine_my_rules', file))
      refute_match(/log\(:info/, src, file)
    end
    refute_match(/logger\.info\("\[redmine_my_rules\]\[callbacks\] version=/, File.read(File.join(PLUGIN_ROOT, 'lib/redmine_my_rules/patches/workflow_patch.rb')))
  end

  def test_patch_installation_is_retried_safely_in_both_boot_phases
    source = File.read(File.join(PLUGIN_ROOT, 'lib/redmine_my_rules.rb'))

    assert_equal 2, source.scan(/RedmineMyRules\.install_patches_safely!/).size
    assert_includes source, 'patch_install_deferred'
    assert_includes source, 'migrate_legacy_data_safely!'
    assert_includes source, "install_patches_safely!('after_initialize')"
  end

  def test_only_after_save_emits_the_issue_summary_info_line
    runner = File.read(File.join(PLUGIN_ROOT, 'lib/redmine_my_rules/workflow_runner.rb'))
    patch = File.read(File.join(PLUGIN_ROOT, 'lib/redmine_my_rules/patches/workflow_patch.rb'))

    refute_match(/logger\.info/, runner)
    assert_includes patch, 'after_save: ran #{instance_variable_get'
  end

  def test_post_save_workflow_errors_are_preserved_for_the_flash
    patch = File.read(File.join(PLUGIN_ROOT, 'lib/redmine_my_rules/patches/workflow_patch.rb'))
    controller = File.read(File.join(PLUGIN_ROOT, 'lib/redmine_my_rules/patches/issues_controller_patch.rb'))

    assert_includes patch, 'status: :workflow_failed'
    assert_includes controller, 'return if @issue.errors.any? && result.nil?'
  end
end

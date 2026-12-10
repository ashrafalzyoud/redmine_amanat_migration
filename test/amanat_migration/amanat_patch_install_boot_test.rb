# frozen_string_literal: true
# Regression for Redmine 5+ boot order: plugin init.rb is itself evaluated
# inside Redmine's to_prepare, so nested to_prepare callbacks never run.
require 'minitest/autorun'
require 'pathname'
require 'tmpdir'

module Rails
  FAKE_ROOT = Pathname.new(Dir.mktmpdir('amanat-boot'))
  def self.root = FAKE_ROOT
  def self.configuration = self
  def self.to_prepare(&block); (@prepare_hooks ||= []) << block; end
  def self.logger; @logger ||= Object.new.tap { |logger| def logger.info(*) = nil; def logger.warn(*) = nil; def logger.error(*) = nil }; end
  def self.application
    @application ||= Struct.new(:config).new(Struct.new(:hooks) { def after_initialize(&block); hooks << block; end }.new([]))
  end
end

module Redmine
  module Hook
    class ViewListener
      def self.render_on(*) = nil
    end
  end
  class Plugin
    def self.register(_key, &block)
      new.instance_eval(&block)
    end
    def method_missing(_name, *args, **kwargs, &block)
      # Emulates registration options and block-style project_module.
      instance_eval(&block) if block
      nil
    end
    def respond_to_missing?(_name, _include_private = false) = true
  end
end

class IssuesController
  private
  def save_issue_with_child_records = true
end

class Issue
  def self.validate(*args)
    (@validations ||= []) << args
  end
  def self.after_commit(*args, **kwargs)
    (@after_commit_hooks ||= []) << [args, kwargs]
  end
  def self.registered_validations = @validations || []
  def self.registered_after_commit_hooks = @after_commit_hooks || []
end

PLUGIN_INIT = File.expand_path('../../init.rb', __dir__)
load PLUGIN_INIT

class PatchInstallBootTest < Minitest::Test
  def test_save_patch_loaded_without_nesting_to_prepare
    assert_includes IssuesController.ancestors, RedmineAmanatMigration::IssuesControllerPatch
    assert_equal RedmineAmanatMigration::IssuesControllerPatch,
                 IssuesController.instance_method(:save_issue_with_child_records).owner
    assert_includes Issue.ancestors, RedmineAmanatMigration::IssuePatch
    assert_equal 1, Issue.registered_validations.length
    assert_equal 0, Issue.registered_after_commit_hooks.length
  end

  def test_init_is_idempotent_for_redmine_reloading
    load PLUGIN_INIT
    assert_equal 1, IssuesController.ancestors.count(RedmineAmanatMigration::IssuesControllerPatch)
    assert_equal 1, Issue.ancestors.count(RedmineAmanatMigration::IssuePatch)
    assert_equal 1, Issue.registered_validations.length
    assert_equal 0, Issue.registered_after_commit_hooks.length
  end
end


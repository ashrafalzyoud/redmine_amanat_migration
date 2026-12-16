# frozen_string_literal: true

require_relative 'test_helper'

class Principal < Struct.new(:id, :roles, :admin)
  class << self
    attr_accessor :records

    def where(id:)
      records.select { |principal| id.include?(principal.id) }
    end
  end
end

class User < Principal
  alias admin? admin

  attr_writer :groups

  def groups
    @groups || []
  end

  def roles_for_project(_project)
    roles
  end

  def active?
    true
  end
end

class Group < Principal
  def self.find_by(id:)
    Principal.records.find { |principal| principal.is_a?(Group) && principal.id == id }
  end

  def givable?
    true
  end
end

class Member
  def self.find_by(project_id:, user_id:)
    return unless project_id == 11

    Principal.where(id: [user_id]).first
  end
end

class WatcherPolicyTest < Minitest::Test
  Settings = RedmineMyRules::ProjectRuleSettings
  Runner = RedmineMyRules::WorkflowRunner
  Role = Struct.new(:issues_visibility, :allowed_tracker) do
    def permissions_tracker?(permission, tracker)
      permission == :view_issues && tracker == allowed_tracker
    end
  end
  Project = Struct.new(:enabled) do
    def module_enabled?(name)
      enabled && name == 'shared_rules'
    end

    def custom_field_value(_id)
      nil
    end

    def identifier = 'at-16'
  end

  class Issue < Struct.new(:assigned_to_id, :author_id, :watcher_ids, :project)
    prepend RedmineMyRules::Patches::IssueCallbacksPatch

    def persisted? = true
    def project_id = 11
    def tracker = 128
    def tracker_id = tracker
    def watchers = self
    def parent = nil
    def pluck(field) = field == :user_id ? watcher_ids.dup : []
    def watcher_users = self
    def reset = nil
    def add_watcher(principal) = watcher_ids << principal.id

    def where(user_id:)
      Struct.new(:watcher_ids, :ids) do
        def delete_all
          watcher_ids.reject! { |id| ids.include?(id) }
        end
      end.new(watcher_ids, user_id)
    end

    private

    def auto_watcher?(_user) = true
  end

  def setup
    reset_settings!
    Settings.replace_data('project_rules' => { '11' => [Settings::LEGACY_AUTO_WATCHER_KEY] })
    @limited = Role.new('own', 128)
    @all = Role.new('all', 128)
  end

  def test_after_save_keeps_groups_only_and_native_auto_watch_cannot_undo_it
    author = User.new(1, [@limited], false)
    assignee = Group.new(2, [@limited], false)
    manual_limited = Group.new(3, [@limited], false)
    full_visibility = User.new(4, [@all], false)
    admin = User.new(5, [@all], true)
    Principal.records = [author, assignee, manual_limited, full_visibility, admin]
    issue = Issue.new(2, 1, [3, 4, 5], Project.new(true))

    assert Runner.call(issue, :after_save)
    # persons (admin included) are removed, the limited manual group stays, the assignee group is added
    assert_equal [2, 3], issue.watcher_ids.sort
    refute issue.send(:auto_watcher?, full_visibility)
    refute issue.send(:auto_watcher?, admin)
    assert Runner.call(issue, :after_save)
    assert_equal [2, 3], issue.watcher_ids.sort
  end

  def test_limited_person_is_replaced_by_his_limited_groups
    limited_group = Group.new(7, [@limited], false)
    view_all_group = Group.new(8, [@all], false)
    person = User.new(1, [@limited], false)
    person.groups = [limited_group, view_all_group]
    Principal.records = [person, limited_group, view_all_group]
    issue = Issue.new(nil, 1, [1, 8], Project.new(true))

    assert Runner.call(issue, :after_save)
    # the person goes, his limited group comes, the group that sees everything goes
    assert_equal [7], issue.watcher_ids.sort
  end

  def test_admin_and_full_visibility_person_get_no_replacement_groups
    group = Group.new(7, [@limited], false)
    admin = User.new(5, [@limited], true)
    admin.groups = [group]
    viewer = User.new(4, [@all], false)
    viewer.groups = [group]
    Principal.records = [admin, viewer, group]
    issue = Issue.new(nil, nil, [4, 5], Project.new(true))

    assert Runner.call(issue, :after_save)
    assert_empty issue.watcher_ids
  end

  def test_protected_project_group_and_central_group_are_not_removed
    project = Project.new(true)
    project.define_singleton_method(:custom_field_value) { |_id| 602 }
    project_group = Group.new(602, [@all], false)
    central_group = Group.new(629, [@all], false)
    Principal.records = [project_group, central_group]
    issue = Issue.new(nil, nil, [602, 629], project)
    issue.define_singleton_method(:tracker) { 121 }

    assert Runner.call(issue, :after_save)
    assert_equal [602, 629], issue.watcher_ids.sort
  end

  def test_central_tender_group_629_is_added_on_listed_projects
    central = Group.new(629, [@limited], false)
    Principal.records = [central]
    issue = Issue.new(nil, nil, [], Project.new(true))
    issue.define_singleton_method(:tracker) { 121 }

    assert Runner.call(issue, :after_save)
    assert_equal [629], issue.watcher_ids
  end


  def test_visibility_is_checked_for_the_issue_tracker_and_for_group_project_membership
    assignee = Group.new(2, [@all], false)
    Principal.records = [assignee]
    issue = Issue.new(2, 1, [2], Project.new(true))

    assert Runner.call(issue, :after_save)
    assert_empty issue.watcher_ids

    other_tracker_assignee = Group.new(3, [Role.new('all', 129)], false)
    Principal.records = [other_tracker_assignee]
    issue = Issue.new(3, 1, [], Project.new(true))

    assert Runner.call(issue, :after_save)
    assert_equal [3], issue.watcher_ids
  end

  def test_outside_shared_rule_scope_leaves_native_watchers_alone
    issue = Issue.new(nil, nil, [4], Project.new(false))

    assert Runner.call(issue, :after_save)
    assert_equal [4], issue.watcher_ids
    assert issue.send(:auto_watcher?, nil)
  end

  def test_legacy_watcher_selection_survives_import
    transfer = RedmineMyRules::Services::RuleSettingsTransfer
    json = JSON.generate('format' => transfer::FORMAT, 'version' => 1,
                         'project_rules' => { '11' => [Settings::LEGACY_AUTO_WATCHER_KEY] })

    result = transfer.import({}, json, valid_keys: [Settings::UNIFIED_ASSIGNMENT_KEY])
    assert_empty result.ignored
    assert_equal [Settings::UNIFIED_ASSIGNMENT_KEY], result.data['project_rules']['11']
  end
end

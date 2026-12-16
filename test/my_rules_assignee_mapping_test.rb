# frozen_string_literal: true

require_relative 'test_helper'

class User
  class << self
    attr_accessor :current
  end
end

class AssigneeMappingTest < Minitest::Test
  SCRIPT_PATH = File.join(PLUGIN_ROOT, 'workflows/shared/before_save/018_الحالة_والمحال_اليه_النهائي_before_save.rb')

  Actor = Struct.new(:id, :group_ids, :roles, :admin, :logged) do
    def roles_for_project(_project) = roles
    def admin? = admin
    def logged? = logged
  end

  Role = Struct.new(:issues_visibility, :visible_trackers) do
    def permissions_tracker?(permission, tracker)
      permission == :view_issues && visible_trackers.include?(tracker)
    end
  end

  class FakeErrors < Array
    def add(_attribute, message)
      self << message
    end
  end

  ProjectStub = Struct.new(:fields) do
    def custom_field_value(field_id) = fields[field_id]
  end

  class FakeIssue
    attr_accessor :assigned_to_id
    attr_reader :id, :status_id, :tracker_id, :project, :errors

    def initialize(status:, tracker: 1, fields: {}, assigned_to: nil, new_record: true, saved_assignee: nil, id: 17)
      @id = id
      @status_id = status
      @tracker_id = tracker
      @fields = fields
      @assigned_to_id = assigned_to
      @project = ProjectStub.new(fields)
      @errors = FakeErrors.new
      @new_record = new_record
      @saved_assignee = saved_assignee
    end

    def new_record? = @new_record
    def tracker = tracker_id
    def custom_field_value(field_id) = @fields[field_id]

    def attribute_in_database(name)
      @saved_assignee if name == 'assigned_to_id'
    end
  end

  def teardown
    User.current = nil
  end

  def run_rule(issue, path = SCRIPT_PATH)
    source = File.read(path, encoding: 'UTF-8')
    RedmineMyRules::WorkflowRunner.send(:execute_script, issue, source, path)
  end

  def test_field_12_mapping_across_statuses_and_trackers
    expected = { '25' => 59, '26' => 60, '24' => 58, '23' => 57, '539' => 236 }
    statuses = [4, 5, 56, 54, 43, 26, 31, 18, 19, 20, 21, 22, 41]
    checks = statuses.map { |status| [status, 1] }
    checks.concat((9..17).to_a.product([123, 124, 232, 233, 234, 235]))

    checks.each do |status, tracker|
      expected.each do |value, assignee|
        issue = FakeIssue.new(status: status, tracker: tracker, fields: { 12 => value })
        run_rule(issue, tracker == 1 ? SCRIPT_PATH : procurement_path)
        assert_equal assignee, issue.assigned_to_id, "status=#{status}, tracker=#{tracker}, field=#{value}"
      end
    end
  end

  def test_trackers_121_and_122_keep_fixed_assignments
    (9..17).each do |status|
      { 121 => 70, 122 => 69 }.each do |tracker, assignee|
        issue = FakeIssue.new(status: status, tracker: tracker, fields: { 12 => '539' })
        run_rule(issue, procurement_path)
        assert_equal assignee, issue.assigned_to_id
      end
    end
  end

  def procurement_path
    rule = RedmineMyRules::WorkflowRunner::MANIFEST.find { |entry| entry['key'] == '018_procurement_assignment' }
    File.join(PLUGIN_ROOT, rule.fetch('events').fetch('before_save'))
  end

  def test_procurement_skips_status_41_and_shared_skips_procurement_mapping
    tender = FakeIssue.new(status: 41, tracker: 121, fields: { 10 => '18', 12 => '539' })
    run_rule(tender, procurement_path)
    assert_nil tender.assigned_to_id

    shared = FakeIssue.new(status: 9, tracker: 121, fields: { 12 => '539' })
    run_rule(shared)
    assert_nil shared.assigned_to_id
  end

  def test_assignment_rules_are_mutually_exclusive_in_a_mixed_project
    settings = RedmineMyRules::ProjectRuleSettings
    runner = RedmineMyRules::WorkflowRunner
    shared, procurement = settings::ASSIGNMENT_KEYS.map { |key| runner::MANIFEST.find { |rule| rule['key'] == key } }
    project = Struct.new(:id, :modules) { def module_enabled?(name) = modules.include?(name) }.new(11, %w[procurement shared_rules])
    issue = Struct.new(:project, :tracker_id).new(project, 121)
    settings.replace_data('project_rules' => { '11' => settings::ASSIGNMENT_KEYS })

    refute runner.send(:enabled_for_project?, shared, issue)
    assert runner.send(:enabled_for_project?, procurement, issue)
    project.modules = ['procurement']
    assert runner.send(:enabled_for_project?, procurement, issue)
    project.modules = %w[procurement shared_rules]
    issue.tracker_id = 128
    assert runner.send(:enabled_for_project?, shared, issue)
    refute runner.send(:enabled_for_project?, procurement, issue)

    issue.tracker_id = 121
    path = procurement.fetch('events').fetch('before_save')
    Setting.plugin_redmine_amanat_migration = { 'workflow_script_topics' => { runner.settings_path(path) => 'tenders' } }
    assert_equal 'tenders', runner.script_topic(procurement, path)
    refute runner.send(:enabled_for_project?, procurement, issue, topic: 'tenders')
    assert runner.send(:enabled_for_project?, shared, issue)
    project.modules << 'tenders'
    assert runner.send(:enabled_for_project?, procurement, issue, topic: 'tenders')
    refute runner.send(:enabled_for_project?, shared, issue)
  ensure
    reset_settings!
  end

  def test_arzaq_direct_purchase_status_43_goes_to_group_236_in_listed_projects
    issue = FakeIssue.new(status: 43, tracker: 162, fields: { 12 => '25' })
    issue.project.define_singleton_method(:identifier) { 'dir-407' }
    run_rule(issue)
    assert_equal 236, issue.assigned_to_id

    other = FakeIssue.new(status: 43, tracker: 162, fields: { 12 => '25' })
    other.project.define_singleton_method(:identifier) { 'dir-1' }
    run_rule(other)
    assert_equal 59, other.assigned_to_id
  end

  def test_status_41_and_tender_trackers_fall_back_to_group_57_without_field_value
    issue = FakeIssue.new(status: 41, tracker: 1, fields: { 10 => '', 12 => '' })
    run_rule(issue)
    assert_equal 57, issue.assigned_to_id

    (9..17).each do |status|
      tender = FakeIssue.new(status: status, tracker: 123, fields: { 12 => '' })
      run_rule(tender, procurement_path)
      assert_equal 57, tender.assigned_to_id, "status=#{status}"
    end
  end

  def test_groups_281_and_282_are_allowed_manual_assignees
    [281, 282].each do |group_id|
      issue = FakeIssue.new(status: 1, assigned_to: group_id)
      run_rule(issue)
      assert_empty issue.errors, "group #{group_id}"
    end
  end

  def test_manual_statuses_take_the_assignee_from_integer_field_602
    [SCRIPT_PATH, procurement_path].each do |path|
      [239, 1, 3, 29, 30, 40, 42, 49, 52, 53, 66, 78, 79, 80].each do |status|
        issue = FakeIssue.new(status: status, fields: { 602 => '1234' }, assigned_to: 5)
        run_rule(issue, path)
        assert_equal 1234, issue.assigned_to_id, "status=#{status}"
        assert_empty issue.errors
      end
    end
  end

  def test_manual_status_without_field_602_keeps_the_manual_check
    bad = FakeIssue.new(status: 40, fields: { 602 => '' }, assigned_to: 99_999)
    run_rule(bad)
    refute_empty bad.errors

    ok = FakeIssue.new(status: 40, fields: {}, assigned_to: 28)
    run_rule(ok)
    assert_empty ok.errors
    assert_equal 28, ok.assigned_to_id
  end

  def test_buildings_rule_takes_the_assignee_from_field_602
    path = Dir[File.join(PLUGIN_ROOT, 'workflows/shared/before_save/037_*.rb')].first
    issue = FakeIssue.new(status: 40, fields: { 602 => '77' }, assigned_to: 5)
    issue.instance_variable_set(:@issue, issue)
    run_rule(issue, path)
    assert_equal 77, issue.assigned_to_id
    assert_empty issue.errors
  end

  def test_status_41_prioritizes_field_10_over_field_12
    { '18' => 70, '19' => 69 }.each do |value, assignee|
      issue = FakeIssue.new(status: 41, fields: { 10 => value, 12 => '539' })
      run_rule(issue)
      assert_equal assignee, issue.assigned_to_id
    end
  end

  def test_fixed_status_assignments_and_unknown_field_value
    expected = { 6 => 70, 55 => 69, 2 => 56, 32 => 61, 44 => 62, 36 => 63,
                 45 => 72, 46 => 65, 47 => 64, 37 => 66, 38 => 67, 39 => 68, 69 => 241 }
    expected.each do |status, assignee|
      issue = FakeIssue.new(status: status)
      run_rule(issue)
      assert_equal assignee, issue.assigned_to_id
    end

    issue = FakeIssue.new(status: 4, fields: { 12 => '999' }, assigned_to: 25)
    run_rule(issue)
    assert_equal 25, issue.assigned_to_id
  end

  def test_manual_status_preserves_an_allowed_assignee_and_rejects_other_assignees
    valid = FakeIssue.new(status: 239, assigned_to: 25)
    invalid = FakeIssue.new(status: 239, assigned_to: 999)

    run_rule(valid)
    run_rule(invalid)

    assert_equal 25, valid.assigned_to_id
    assert_empty valid.errors
    assert_equal ['يرجى اختيار الإدارة المعنية كمحال إليه.'], invalid.errors
  end

  def test_saved_assignee_and_group_member_can_route_an_existing_issue
    [[305, []], [999, [305]]].each do |id, groups|
      User.current = Actor.new(id, groups, [], false, true)
      issue = FakeIssue.new(status: 6, new_record: false, assigned_to: 25, saved_assignee: 305)

      run_rule(issue)

      assert_equal 70, issue.assigned_to_id
      assert_empty issue.errors
    end
  end

  def test_changing_assignment_does_not_grant_permission_to_edit
    User.current = Actor.new(25, [], [Role.new('all', [999])], false, true)
    issue = FakeIssue.new(status: 6, tracker: 121, new_record: false, assigned_to: 25, saved_assignee: 305)

    run_rule(issue)

    assert_equal 25, issue.assigned_to_id
    refute_empty issue.errors
  end

  def test_tracker_visibility_all_allows_an_editor_who_is_not_assigned
    User.current = Actor.new(25, [], [Role.new('all', [121])], false, true)
    issue = FakeIssue.new(status: 6, tracker: 121, new_record: false, saved_assignee: 305)

    run_rule(issue)

    assert_equal 70, issue.assigned_to_id
    assert_empty issue.errors
  end

  def test_admin_bypasses_saved_assignment_guard
    User.current = Actor.new(25, [], [], true, true)
    issue = FakeIssue.new(status: 6, new_record: false, saved_assignee: 305)

    run_rule(issue)

    assert_equal 70, issue.assigned_to_id
    assert_empty issue.errors
  end

  def test_existing_workflow_can_update_a_different_issue_without_granting_edit_permission
    User.current = Actor.new(25, [], [], false, true)
    parent = FakeIssue.new(status: 6, new_record: false, saved_assignee: 305)
    workflow_context = Struct.new(:run_parent_rule).new(-> { run_rule(parent) })

    RedmineMyRules::WorkflowRunner.send(:execute_script, workflow_context, 'run_parent_rule.call', __FILE__)

    assert_equal 70, parent.assigned_to_id
    assert_empty parent.errors
    run_rule(parent)
    refute_empty parent.errors
  end

  def test_redmine_derived_parent_save_exempts_only_the_record_being_recalculated
    User.current = Actor.new(25, [], [], false, true)
    parent = FakeIssue.new(status: 6, new_record: false, saved_assignee: 305)
    unrelated = FakeIssue.new(status: 6, new_record: false, saved_assignee: 305, id: 18)
    native_model = Class.new do
      def recalculate_attributes_for(_issue_id)
        yield
      end
    end
    native_model.prepend RedmineMyRules::Patches::IssueCallbacksPatch

    native_model.new.send(:recalculate_attributes_for, parent.id) do
      run_rule(parent)
      run_rule(unrelated)
    end

    assert_empty parent.errors
    refute_empty unrelated.errors
    run_rule(parent)
    refute_empty parent.errors
  end
end

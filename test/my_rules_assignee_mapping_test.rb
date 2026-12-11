# frozen_string_literal: true

require_relative 'test_helper'

class AssigneeMappingTest < Minitest::Test
  SCRIPT_PATH = File.join(PLUGIN_ROOT, 'workflows/shared/before_save/018_الحالة_والمحال_اليه_النهائي_before_save.rb')
  ROUTER = RedmineMyRules::Services::ProjectAssigneeRouter

  class FakeErrors
    attr_reader :messages

    def initialize
      @messages = []
    end

    def add(_attribute, message)
      @messages << message
    end

    def full_messages
      messages
    end
  end

  class FakeProject
    def initialize(tenders: false, group_id: nil)
      @tenders = tenders
      @group_id = group_id
    end

    def module_enabled?(name)
      name == 'tenders' && @tenders
    end

    def custom_field_value(field_id)
      field_id.to_i == 602 ? @group_id : nil
    end
  end

  class FakeIssue
    attr_accessor :status_id, :tracker_id, :assigned_to_id, :project, :project_id
    attr_reader :id, :errors

    def initialize(status:, tracker: 1, fields: {}, assigned_to: nil, project: FakeProject.new)
      @id = 12_345
      @status_id = status
      @tracker_id = tracker
      @fields = fields.transform_keys(&:to_i)
      @assigned_to_id = assigned_to
      @project = project
      @project_id = 321
      @errors = FakeErrors.new
      @issue = self
    end

    def custom_field_value(field_id)
      @fields[field_id.to_i]
    end
  end

  def run_rule(issue)
    source = File.read(SCRIPT_PATH, encoding: 'UTF-8')
    RedmineMyRules::WorkflowRunner.send(:execute_script, issue, source, SCRIPT_PATH)
  end

  # Avoid the optional minitest/mock gem, which is not installed on every
  # Redmine server. Restore the original singleton method even if an assertion
  # fails, so stubs cannot leak into later tests.
  def with_router_stub(method_name, replacement)
    original = ROUTER.method(method_name)
    ROUTER.define_singleton_method(method_name, &replacement)
    yield
  ensure
    ROUTER.define_singleton_method(method_name, original) if original
  end

  def test_field_12_mappings_are_fixed_for_general_statuses_including_tender_projects
    expected = { '25' => 59, '26' => 60, '24' => 58, '23' => 57, '539' => 236 }
    statuses = [4, 5, 56, 54, 43, 26, 31, 18, 19, 20, 21, 22]

    statuses.each do |status|
      expected.each do |option, user_id|
        [false, true].each do |tenders_enabled|
          group_id = 34 if tenders_enabled
          issue = FakeIssue.new(status: status, fields: { 12 => option }, project: FakeProject.new(tenders: tenders_enabled, group_id: group_id))
          run_rule(issue)
          assert_equal user_id, issue.assigned_to_id, "status=#{status}, tenders=#{tenders_enabled}, field 12 option=#{option}"
        end
      end
    end
  end

  def test_tracker_121_and_122_keep_their_fixed_assignments
    (9..17).each do |status|
      [[121, 70], [122, 69]].each do |tracker, user_id|
        issue = FakeIssue.new(status: status, tracker: tracker)
        run_rule(issue)
        assert_equal user_id, issue.assigned_to_id, "status=#{status}, tracker=#{tracker}"
      end
    end
  end

  def test_tracker_123_family_maps_only_the_four_supported_field_12_options
    expected = { '25' => 59, '26' => 60, '24' => 58, '23' => 57 }
    trackers = [123, 124, 232, 233, 234, 235]

    (9..17).each do |status|
      trackers.each do |tracker|
        expected.each do |option, user_id|
          issue = FakeIssue.new(status: status, tracker: tracker, fields: { 12 => option })
          run_rule(issue)
          assert_equal user_id, issue.assigned_to_id, "status=#{status}, tracker=#{tracker}, option=#{option}"
        end

        unsupported = FakeIssue.new(status: status, tracker: tracker, fields: { 12 => '539' })
        run_rule(unsupported)
        assert_nil unsupported.assigned_to_id, "status=#{status}, tracker=#{tracker}, option=539"
      end
    end
  end

  def test_tracker_123_family_keeps_fixed_mappings_in_tender_projects
    expected = { '25' => 59, '26' => 60, '24' => 58, '23' => 57 }
    trackers = [123, 124, 232, 233, 234, 235]

    trackers.each do |tracker|
      expected.each do |option, user_id|
        issue = FakeIssue.new(status: 9, tracker: tracker, fields: { 12 => option }, project: FakeProject.new(tenders: true))
        run_rule(issue)
        assert_equal user_id, issue.assigned_to_id, "tender tracker=#{tracker}, field 12 option=#{option}"
      end
    end
  end

  def test_status_41_prioritizes_custom_field_10_then_routes_field_12
    assert_assignment = lambda do |field_10, field_12, expected|
      issue = FakeIssue.new(status: 41, fields: { 10 => field_10, 12 => field_12 })
      run_rule(issue)
      assert_equal expected, issue.assigned_to_id, "field_10=#{field_10}, field_12=#{field_12}"
    end

    assert_assignment.call('18', '25', 70)
    assert_assignment.call('19', '26', 69)
    assert_assignment.call('20', '25', 59)
    assert_assignment.call('20', '26', 60)
    assert_assignment.call('20', '24', 58)
    assert_assignment.call('20', '23', 57)
    issue = FakeIssue.new(status: 41, fields: { 10 => '20', 12 => '539' })
    run_rule(issue)
    assert_nil issue.assigned_to_id, "field_10=20, field_12=539"

    tender_project = FakeProject.new(tenders: true)
    issue = FakeIssue.new(status: 41, fields: { 10 => '20', 12 => '25' }, project: tender_project)
    run_rule(issue)
    assert_equal 59, issue.assigned_to_id
  end

  def test_remaining_fixed_status_assignments_are_preserved
    expected = { 6 => 70, 55 => 69, 2 => 56, 32 => 61, 44 => 62, 36 => 63,
                 45 => 72, 46 => 65, 47 => 64, 37 => 66, 38 => 67, 39 => 68, 69 => 241 }

    expected.each do |status, user_id|
      issue = FakeIssue.new(status: status)
      run_rule(issue)
      assert_equal user_id, issue.assigned_to_id, "status=#{status}"
    end
  end

  def test_blank_602_falls_back_to_the_old_assignee_allowlist
    issue = FakeIssue.new(status: 239, assigned_to: 25, project: FakeProject.new(tenders: true))

    run_rule(issue)

    assert_equal 25, issue.assigned_to_id
    assert_empty issue.errors.full_messages
  end

  def test_filled_602_selects_the_group_assignment_path
    project = FakeProject.new(tenders: true, group_id: 34)
    issue = FakeIssue.new(status: 239, assigned_to: 25, project: project)

    with_router_stub(:project_group_configured?, ->(_project) { true }) do
      with_router_stub(:assign_from_project_group_id, ->(target) { target.assigned_to_id = 34; true }) do
        run_rule(issue)
      end
    end

    assert_equal 34, issue.assigned_to_id
    assert_empty issue.errors.full_messages
  end
end

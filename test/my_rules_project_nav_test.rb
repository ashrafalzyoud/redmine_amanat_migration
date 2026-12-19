# frozen_string_literal: true

require_relative 'test_helper'

# The project bar: four groups in one row, the tabs of the current group below.
class ProjectNavWiringTest < Minitest::Test
  ROOT = File.expand_path('..', __dir__)
  PARTIAL = File.read(File.join(ROOT, 'app/views/amanat_migrations/_project_header.html.erb'), encoding: 'UTF-8')
  ROUTES = File.read(File.join(ROOT, 'config/routes.rb'), encoding: 'UTF-8')

  def test_four_groups_with_the_expected_labels
    %w[لمحة\ عامة المالية التقارير الترحيل].each { |label| assert_includes PARTIAL, "label: '#{label}'" }
  end

  def test_every_old_tab_is_still_reachable_except_the_hidden_comparison
    {
      'الموقف المالي' => 'project_amanat_financial_path', 'تنبيهات الموقف المالي' => 'project_amanat_financial_alerts_path',
      'المخصص السنوي الإجمالي' => 'project_amanat_annual_reserves_path', 'فحص الصحة المالية' => 'project_amanat_health_path',
      'الإحصاءات' => 'project_amanat_statistics_path', 'التنبؤ بالصرف' => 'project_amanat_forecast_path',
      'تخطيط المخصصات' => 'project_amanat_planning_path', 'تقرير الإقفال السنوي' => 'project_amanat_closing_path',
      'السجل الزمني' => 'project_amanat_timeline_path', 'ربط بنود الموازنة مع الأمانات المرحلة' => 'project_amanat_budget_links_path',
      'ترحيل البنود' => 'project_amanat_items_path', 'سجل الترحيلات' => 'project_amanat_history_path'
    }.each do |label, helper|
      assert_match(/'#{Regexp.escape(label)}', #{helper}\(@project\)/, PARTIAL, label)
    end
    refute_match(/link_to 'مقارنة السنوات'|, 'مقارنة السنوات',/, PARTIAL)
    assert_match(/%w\[health forecast comparison/, ROUTES, 'the comparison route stays for a later redesign')
  end

  def test_statistics_is_the_first_tab_of_the_financial_group
    financial = PARTIAL[/label: 'المالية'.*?label: 'التقارير'/m]
    assert_operator financial.index("'الإحصاءات'"), :<, financial.index("'الموقف المالي'")
    refute_includes PARTIAL[/label: 'التقارير'.*?label: 'الترحيل'/m], "'الإحصاءات'"
  end

  def test_permissions_still_gate_the_tabs
    assert_match(/can_view = User\.current\.allowed_to\?\(:view_amanat_migration_dashboard, @project\)/, PARTIAL)
    assert_match(/can_migrate = User\.current\.allowed_to\?\(:perform_amanat_migration, @project\)/, PARTIAL)
  end

  def test_the_position_detail_page_stays_under_the_migration_group
    assert_match(/%i\[items position\]/, PARTIAL)
  end
end

# Display screens read the project and its sub-projects; the project column only shows for several projects.
class SubprojectDisplayTest < Minitest::Test
  require_relative '../lib/redmine_amanat_migration/project_dashboard'

  P = Struct.new(:id, :name, :children) do
    def descendants = children || []
  end
  U = Struct.new(:denied) do
    def allowed_to?(_permission, project) = !denied.include?(project.id)
  end
  class FakeDashboard
    ROWS = { 1 => [{ n: 1 }], 2 => [{ n: 2 }, { n: 3 }], 3 => [{ n: 4 }] }.freeze
    def initialize(project:, user:) = @project = project
    def positions = ROWS.fetch(@project.id)
    def overview_positions = positions
  end

  D = RedmineAmanatMigration::ProjectDashboard

  def test_parent_collects_its_own_and_visible_subproject_rows_with_the_project
    child = P.new(2, 'child', [])
    hidden = P.new(3, 'hidden', [])
    parent = P.new(1, 'parent', [child, hidden])
    rows = D.positions_with_subprojects(project: parent, user: U.new([3]), dashboard_class: FakeDashboard)
    assert_equal [1, 2, 3], rows.map { |r| r[:n] }
    assert_equal [1, 2, 2], rows.map { |r| r[:project].id }
    assert D.multiple_projects?(rows)
  end

  def test_single_project_shows_no_project_column
    only = P.new(1, 'only', [])
    rows = D.positions_with_subprojects(project: only, user: U.new([]), dashboard_class: FakeDashboard)
    refute D.multiple_projects?(rows)
  end
end

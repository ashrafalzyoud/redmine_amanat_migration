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

class ProjectGroupsTest < Minitest::Test
  require_relative '../lib/redmine_amanat_migration/project_groups'
  G = RedmineAmanatMigration::ProjectGroups
  P = Struct.new(:id, :name)

  def test_one_project_is_a_single_section_without_a_band
    rows = [{ project: P.new(1, 'a'), n: 1 }, { project: P.new(1, 'a'), n: 2 }]
    groups = G.groups(rows) { |r| r[:project] }
    assert_equal 1, groups.size
    assert_nil groups.first.first
    refute G.multiple?(groups)
  end

  def test_several_projects_become_ordered_sections_with_their_rows
    a = P.new(1, 'a')
    b = P.new(2, 'b')
    rows = [{ project: a, n: 1 }, { project: b, n: 2 }, { project: a, n: 3 }]
    groups = G.groups(rows) { |r| r[:project] }
    assert_equal [a, b], groups.map(&:first)
    assert_equal [[1, 3], [2]], groups.map { |_p, items| items.map { |r| r[:n] } }
    assert G.multiple?(groups)
  end

  def test_rows_without_a_project_stay_one_plain_section
    groups = G.groups([{ n: 1 }]) { |r| r[:project] }
    refute G.multiple?(groups)
  end
end

class ProjectSectionsWiringTest < Minitest::Test
  ROOT = File.expand_path('..', __dir__)

  def view(path) = File.read(File.join(ROOT, path), encoding: 'UTF-8')

  def test_every_position_screen_uses_project_sections_not_a_column
    %w[app/views/amanat_migrations/project_dashboard.html.erb app/views/amanat_migrations/project_financial.html.erb
       app/views/amanat_migrations/project_statistics.html.erb app/views/amanat_migrations/project_financial_alerts.html.erb
       app/views/amanat_migrations/project_annual_reserves.html.erb app/views/amanat_financial_reports/health.html.erb
       app/views/amanat_financial_reports/forecast.html.erb app/views/amanat_financial_reports/planning.html.erb
       app/views/amanat_financial_reports/closing.html.erb app/views/amanat_financial_reports/timeline.html.erb].each do |path|
      source = view(path)
      assert_includes source, 'ProjectGroups.groups', path
      assert_includes source, 'project_band', path
      refute_includes source, '<th>المشروع</th>', path
    end
  end
end

class CommandCenterBackLinkTest < Minitest::Test
  ROOT = File.expand_path('..', __dir__)

  def test_admin_screens_link_back_to_the_command_center
    %w[app/views/amanat_financial_control/index.html.erb app/views/amanat_performance/index.html.erb
       app/views/amanat_followups/index.html.erb app/views/amanat_financial_trace/index.html.erb
       app/views/my_rules/rules_manager/index.html.erb].each do |path|
      assert_includes File.read(File.join(ROOT, path), encoding: 'UTF-8'), "render 'amanat_command_center/back'", path
    end
    assert_includes File.read(File.join(ROOT, 'app/views/amanat_command_center/_back.html.erb'), encoding: 'UTF-8'), 'amanat_command_center_path'
  end
end

class CommandCenterFiltersAndGuideTest < Minitest::Test
  ROOT = File.expand_path('..', __dir__)

  def read(path) = File.read(File.join(ROOT, path), encoding: 'UTF-8')

  def test_project_filters_use_the_three_project_fields
    source = read('app/controllers/amanat_command_center_controller.rb')
    assert_includes source, '542 => '
    assert_includes source, '561 => '
    assert_includes source, '570 => '
    assert_includes source, "customized_type: 'Project'"
  end

  def test_view_keeps_filters_in_paging_and_simulation
    view = read('app/views/amanat_command_center/index.html.erb')
    assert_includes view, '@keep.merge'
    assert_includes view, 'pf[#{id}]'
    assert_includes view, 'amanat_command_center_guide_path'
  end

  def test_guide_route_and_every_screen_documented
    assert_includes read('config/routes.rb'), 'amanat_command_center_guide'
    guide = read('app/views/amanat_command_center/guide.html.erb')
    ['مطابقة الأرصدة', 'مركز التدقيق', 'مركز الرقابة المالية', 'التتبع المالي', 'متابعة التحديثات', 'الأداء', 'مدير القواعد'].each do |name|
      assert_includes guide, name
    end
  end

  def test_command_center_counts_active_projects_only
    assert_includes read('app/controllers/amanat_command_center_controller.rb'), 'Project::STATUS_ACTIVE'
  end

  def test_budget_class_filter_is_multi_select_on_field_539
    source = read('app/controllers/amanat_command_center_controller.rb')
    assert_includes source, 'MULTI_FILTERS'
    [539, 447, 536, 537].each { |id| assert_includes source, id.to_s }
    assert_includes read('app/views/amanat_command_center/index.html.erb'), 'check_box_tag "#{param}[]"'
  end

  def test_table_uses_redmine_style_paging
    assert_includes read('app/controllers/amanat_command_center_controller.rb'), 'PER_PAGE_OPTIONS = [25, 50, 100, 150, 200, 250, 300, 400, 500, 1000]'
    pager = read('app/views/amanat_command_center/_pager.html.erb')
    assert_includes pager, 'القادم »'
    assert_includes pager, 'لكل صفحة'
    assert_includes read('app/views/amanat_command_center/index.html.erb'), "render 'amanat_command_center/pager'"
  end

  def test_table_shows_the_project_of_each_position
    assert_includes read('app/views/amanat_command_center/index.html.erb'), '<th>المشروع</th>'
    assert_includes read('app/controllers/amanat_command_center_controller.rb'), 'includes(:project)'
  end

  def test_command_center_is_on_top_menu_behind_a_global_permission
    init = read('init.rb')
    assert_includes init, 'permission :view_amanat_command_center'
    assert_includes init, 'global: true'
    assert_includes init, 'menu :top_menu, :amanat_command_center'
    controller = read('app/controllers/amanat_command_center_controller.rb')
    refute_includes controller, 'before_action :require_admin'
    assert_includes controller, 'allowed_to_condition(User.current, PERMISSION)'
    assert_includes read('config/locales/ar.yml'), 'permission_view_amanat_command_center'
    assert_includes read('config/locales/en.yml'), 'permission_view_amanat_command_center'
  end
end

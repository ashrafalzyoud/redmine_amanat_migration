# frozen_string_literal: true

require 'minitest/autorun'
require 'yaml'

class ProjectDashboardStaticTest < Minitest::Test
  ROOT = File.expand_path('..', __dir__)

  def read(path)
    File.read(File.join(ROOT, path), encoding: 'UTF-8')
  end

  def test_project_module_routes_and_permissions_are_registered
    init = read('init.rb')
    routes = read('config/routes.rb')
    assert_includes init, 'project_module :amanat_migration'
    assert_includes init, ':view_amanat_migration_dashboard'
    assert_includes init, ':perform_amanat_migration'
    assert_includes init, 'project_entry'
    assert_includes init, 'project_budget_links project_annual_reserves'
    assert_includes init, "project.module_enabled?('amanat_migration')"
    assert_includes routes, "to: 'amanat_migrations#project_dashboard'"
    assert_includes routes, "to: 'amanat_migrations#project_financial'"
    assert_includes routes, "to: 'amanat_migrations#project_statistics'"
    assert_includes routes, "to: 'amanat_migrations#project_budget_links'"
    assert_includes routes, "to: 'amanat_migrations#project_annual_reserves'"
    assert_includes routes, "to: 'amanat_migrations#project_items'"
    assert_includes routes, "to: 'amanat_migrations#project_history'"
    assert_includes routes, "to: 'amanat_migrations#position_detail'"
  end

  def test_dashboard_uses_tracker_184_and_confirmed_summary_fields
    service = read('lib/redmine_amanat_migration/project_dashboard.rb')
    catalog = read('lib/redmine_amanat_migration/budget_line_catalog.rb')
    assert_includes service, 'Configuration.id(:trackers, :tender_financial_position)'
    ids = YAML.load_file(File.join(ROOT, 'config/ids.yml'))
    assert_equal({'observed'=>456, 'referral'=>458, 'paid'=>459, 'unpaid'=>460, 'savings'=>465, 'submitted'=>488},
                 ids.fetch('dashboard_summary_fields'))
    assert_equal 448, ids.fetch('fields').fetch('amanat_type')
    assert_equal 541, ids.fetch('fields').fetch('amanat_budget_key')
    assert_includes service, "fetch('amanat_type')"
    assert_includes service, "fetch('amanat_budget_key')"
    assert_includes service, 'ordinary_types = type_ids - trust_tracker_ids'
    assert_includes service, 'item_key = trust_tracker_ids.include?(type_id) ?'
    assert_includes service, 'def display_number(field, stored_value)'
    assert_equal({'annual_budget'=>454, 'remaining_budget'=>468, 'purchase_count'=>466, 'canceled_count'=>586, 'net_purchase_count'=>707,
                  'transferred_count'=>708, 'referred_count'=>529, 'in_progress_count'=>709, 'not_transferred_count'=>706},
                 ids.fetch('dashboard_overview_fields'))
    assert_includes service, 'migrated_companies: migrated_company_nodes'
    assert_includes catalog, 'number_label_sort_key(entry[:general_label])'
    assert_includes catalog, 'number_label_sort_key(entry[:sub_label])'
  end

  def test_refresh_is_limited_to_selected_position_tree_and_reports_partial_results
    controller = read('app/controllers/amanat_migrations_controller.rb')
    assert_includes controller, 'row[:issue].id == item.id || row[:companies].any?'
    assert_includes controller, 'row[:migrated_companies].any?'
    assert_includes controller, 'TenderFinancialRefresh.call(item)'
    assert_includes controller, 'flash[:warning] ='
    assert_includes controller, "refresh_financial_issue!(position, 'حساب الموقف المالي جديد 1')"
    assert_includes controller, "refresh_financial_issue!(reserve, 'حساب المخصص السنوي الاجمالي')"
  end

  def test_migration_and_reversal_refresh_financial_summaries_after_commit
    engine = read('lib/redmine_amanat_migration/engine.rb')
    reversal = read('lib/redmine_amanat_migration/reversal.rb')
    refresh = read('lib/redmine_amanat_migration/post_migration_refresh.rb')
    assert_includes engine, "operation: 'migration'"
    assert_includes reversal, "operation: 'reversal'"
    assert_includes refresh, 'TenderFinancialRefresh.call(issue)'
    assert_includes refresh, ':partial'
  end

  def test_detail_exposes_company_and_payment_refresh_and_manual_commitment
    view = read('app/views/amanat_migrations/position_detail.html.erb')
    engine = read('lib/redmine_amanat_migration/engine.rb')
    transformation = read('lib/redmine_amanat_migration/item_transformation.rb')
    assert_includes view, 'تحديث الشركة'
    assert_includes view, 'تحديث الدفعة'
    assert_includes view, 'amanat_commitment_number'
    assert_includes view, 'preview_selected_issue_amanat_migration_path(item)'
    assert_includes view, 'نوع بند الأمانات المرحّل'
    assert_includes view, 'سجل موقف مالي الإدارة المطابق'
    assert_includes view, 'target_tracker_id'
    assert_includes view, 'رقم الالتزام'
    assert_includes view, '<th>تم الترحيل؟</th>'
    assert_includes view, "row[:state] == :migrated ? 'نعم' : 'لا'"
    assert_includes view, 'link_to item.subject'
    refute_includes view, 'Tracker ##{tracker.id}'
    refute_includes view, 'موقف ##{o[:id]}'
    assert_includes view, 'row[:migrated_companies].any?'
    assert_includes view, 'issue_id: payment.id'
    assert_includes engine, 'ItemTransformation.expected_custom_values(@item_transformation)'
    assert_includes transformation, 'cleared.merge(transformation.fetch(:custom_values))'
    assert_includes view, 'بند الأمانات المرحّل (العام / الفرعي)'
    refute_includes view, '<th>العام</th><th>الفرعي</th>'
  end

  def test_overview_and_statistics_are_independent_pages
    overview = read('app/views/amanat_migrations/project_dashboard.html.erb')
    statistics = read('app/views/amanat_migrations/project_statistics.html.erb')
    assert_includes overview, 'لمحة عامة'
    assert_includes overview, 'الملخص المالي'
    refute_includes overview, 'الإحصاءات'
    assert_includes statistics, 'إحصاءات طلبات الشراء'
    assert_includes statistics, '<th>إجمالي طلبات الشراء</th>'
    assert_includes statistics, '<th>الطلبات بعد استبعاد الملغاة</th>'
    assert_includes statistics, 'نوع البند (رقم عام / فرعي)'
    refute_includes statistics, 'row[:issue].subject'
    refute_includes statistics, '<th>الموضوع</th>'
  end

  def test_each_project_section_has_its_own_view_and_navigation
    header = read('app/views/amanat_migrations/_project_header.html.erb')
    assert_includes header, 'project_amanat_financial_path'
    assert_includes header, 'project_amanat_statistics_path'
    assert_includes header, 'project_amanat_budget_links_path'
    assert_includes header, 'project_amanat_annual_reserves_path'
    assert_includes header, 'project_amanat_items_path'
    assert_includes header, 'project_amanat_history_path'
    %w[project_financial project_statistics project_budget_links project_annual_reserves project_items project_history].each do |name|
      assert File.file?(File.join(ROOT, 'app/views/amanat_migrations', "#{name}.html.erb"))
    end
    history = read('app/views/amanat_migrations/project_history.html.erb')
    assert_includes history, 'text_field_tag :decision'
    assert_includes history, 'text_field_tag :original'
    assert_includes history, 'text_field_tag :migrated'
    assert_includes history, 'group[:decision]'
    assert_includes history, 'group[:subject]'
    assert_includes history, 'entry[:kind]'
    assert_includes history, 'entry[:original]'
    assert_includes history, 'entry[:migrated]'
  end

  def test_new_screens_show_migration_linkage_and_tracker_212_own_financial_fields
    dashboard = read('lib/redmine_amanat_migration/project_dashboard.rb')
    links = read('app/views/amanat_migrations/project_budget_links.html.erb')
    reserves = read('app/views/amanat_migrations/project_annual_reserves.html.erb')
    assert_includes dashboard, 'def budget_link_groups'
    assert_includes dashboard, 'canceled = item.status_id.to_i == ITEM_CANCELED_STATUS_ID'
    assert_includes dashboard, 'eligible: !canceled && !paid'
    assert_includes links, 'ملغاة'
    assert_includes links, 'مسددة كليًا'
    assert_includes links, 'الموقف الإحصائي'
    assert_includes dashboard, "registry_hash('annual_reserve_fields')"
    assert_includes File.read(File.join(ROOT, 'config/ids.yml'), encoding: 'UTF-8'), "annual_total: 566"
    assert_includes reserves, '<th>ID موقف مالي إدارة</th><th>ID المخصص السنوي</th>'
    assert_includes reserves, 'number_with_precision(value, precision: 2'
    refute_includes reserves, 'row[:tracker]&.name'
    assert_includes dashboard, 'tracker_id: ANNUAL_RESERVE_TRACKER_ID, id: parent_ids'
    annual_fields = File.read(File.join(ROOT, 'config/ids.yml'), encoding: 'UTF-8').split(/^annual_reserve_fields:\s*$/, 2).last
    refute_includes annual_fields, 'budget_year: 594'
    refute_includes annual_fields, 'currency: 180'
    refute_includes annual_fields, 'work_item_number: 448'
    refute_includes annual_fields, 'referred_observed: 608'
    alerts = read('app/views/amanat_migrations/project_financial_alerts.html.erb')
    assert_includes alerts, 'المخصص السنوي (454) ناقص المرصود (456)'
    assert_includes alerts, 'المرصود (456) ناقص الإحالة (458)'
  end

  def test_budget_links_filter_work_items_and_show_two_row_summary_with_expandable_details
    dashboard = read('lib/redmine_amanat_migration/project_dashboard.rb')
    view = read('app/views/amanat_migrations/project_budget_links.html.erb')
    assert_includes dashboard, "fetch('budget_work_item_class')"
    ids = File.read(File.join(ROOT, 'config/ids.yml'), encoding: 'UTF-8')
    assert_includes ids, 'budget_work_item_class: 719'
    assert_includes ids, "budget_work_item_class: '1434'"
    assert_includes dashboard, 'ids = CustomValue.where(customized_type: \'Issue\', customized_id: items.map(&:id)'
    assert_includes view, 'amanat-link-source-row'
    assert_includes view, 'amanat-link-target-row'
    assert_includes view, 'amanat-link-group-collapsible'
    assert_includes view, '<details class="amanat-link-section amanat-link-collapsible">'
    assert_includes view, 'الموقف الإحصائي'
    assert_includes view, 'الوفر المالي'
  end

  def test_history_groups_migration_tree_and_searches_decision_and_both_sides
    controller = read('app/controllers/amanat_migrations_controller.rb')
    transformation = read('lib/redmine_amanat_migration/item_transformation.rb')
    engine = read('lib/redmine_amanat_migration/engine.rb')
    assert_includes controller, 'def build_project_history_groups'
    assert_includes controller, "'البند الرئيسي'"
    assert_includes controller, "'الشركة'"
    assert_includes controller, "'الدفعة'"
    assert_includes controller, 'def history_issue_search(term)'
    assert_includes transformation, 'decision_number: issue.custom_field_value(decision_id).to_s'
    assert_includes engine, 'decision_number: @item_transformation[:decision_number]'
  end

  def test_migration_position_list_is_a_table_and_shows_numbers_only_for_trust_trackers
    view = read('app/views/amanat_migrations/project_items.html.erb')
    dashboard = read('lib/redmine_amanat_migration/project_dashboard.rb')
    controller = read('app/controllers/amanat_migrations_controller.rb')
    assert_includes view, '<table'
    assert_includes view, 'row[:item_count]'
    assert_includes view, 'row[:migrated_count]'
    assert_includes view, 'row[:remaining_count]'
    assert_includes view, '#719 = 1434'
    assert_includes dashboard, 'def migration_positions'
    assert_includes dashboard, 'budget_link_groups.select { |group| group[:counts][:remaining].positive? }'
    assert_includes dashboard, '.map { |group| group[:source_position].id }.to_set'
    assert_includes controller, '@positions = dashboard.migration_positions'
    assert_includes view, 'tender_tracker_ids(:trust)'
    refute_includes view, 'amanat-migration-position-grid'
  end
end

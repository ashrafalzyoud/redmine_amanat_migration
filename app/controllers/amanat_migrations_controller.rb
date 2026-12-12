# frozen_string_literal: true
require "erb"
require_relative "../../lib/redmine_amanat_migration/save_feedback"

class AmanatMigrationsController < ApplicationController
  before_action :require_login
  before_action :find_item_and_check_access, only: %i[preview select_destination preview_selection create]
  before_action :find_amanat_project_and_authorize, only: %i[project_entry project_dashboard project_financial project_financial_alerts project_statistics project_budget_links project_annual_reserves project_items project_history position_detail refresh_position refresh_work_item refresh_all_positions]
  before_action :require_amanat_refresh_permission, only: %i[refresh_position refresh_work_item refresh_all_positions]
  before_action :require_admin_for_audit, only: %i[audit_index audit_show reverse]
  protect_from_forgery with: :exception
  helper_method :migration_preview_field_name, :migration_preview_field_value

  def preview
    @budget_line_options = budget_line_options
    return render_budget_line_setup_needed if @budget_line_options.empty?

    render :select_destination
  rescue RedmineAmanatMigration::ConfigurationError => e
    @configuration_problem = e.message
    render :setup_needed, status: :unprocessable_entity
  rescue RedmineAmanatMigration::Error => e
    render_error status: 422, message: e.message
  rescue StandardError => e
    render_error status: 500, message: unexpected_problem(e, 'preview')
  end

  # Select an existing Amanat budget line in this project and enter the
  # commitment number before the migration preview.
  def select_destination
    @budget_line_options = budget_line_options
    return render_budget_line_setup_needed if @budget_line_options.empty?

    render :select_destination
  rescue RedmineAmanatMigration::ConfigurationError => e
    @configuration_problem = e.message
    render :setup_needed, status: :unprocessable_entity
  rescue StandardError => e
    render_error status: 500, message: unexpected_problem(e, 'destination')
  end

  def preview_selection
    @budget_line_options = budget_line_options
    @selected_budget_line_id = params[:amanat_budget_line_id].to_s
    @commitment_number = params[:amanat_commitment_number].to_s
    @dashboard_position_id = params[:dashboard_position_id].to_s
    @dashboard_target_position_id = params[:dashboard_target_position_id].to_s
    @dashboard_target_tracker_id = params[:dashboard_target_tracker_id].to_s
    selected_line = RedmineAmanatMigration::BudgetLineCatalog.find(@issue, @selected_budget_line_id,
                                                                   user: User.current)
    unless selected_line
      @selection_error = l(:amanat_flash_budget_line_unavailable)
      return render :select_destination, status: :unprocessable_entity
    end
    if @commitment_number.strip.empty?
      @selection_error = l(:amanat_flash_commitment_required)
      return render :select_destination, status: :unprocessable_entity
    end

    @engine = RedmineAmanatMigration::Engine.new(
      issue_id: @issue.id, user: User.current,
      budget_line_id: @selected_budget_line_id,
      commitment_number: @commitment_number
    ).prepare!
    @summary = @engine.summary
    prepare_migration_preview_fields
    @title = l(:amanat_preview_title)
    render :preview
  rescue RedmineAmanatMigration::ConfigurationError => e
    @configuration_problem = e.message
    render :setup_needed, status: :unprocessable_entity
  rescue RedmineAmanatMigration::Error => e
    @selection_error = e.message
    @budget_line_options ||= budget_line_options
    render :select_destination, status: :unprocessable_entity
  rescue StandardError => e
    render_error status: 500, message: unexpected_problem(e, 'preview-selection')
  end

  # Recheck the selected budget line and its project scope inside the
  # migration engine's transaction before applying the previewed changes.
  def create
    selected_line_id = params[:amanat_budget_line_id].to_s.strip
    commitment_number = params[:amanat_commitment_number].to_s.strip
    line = RedmineAmanatMigration::BudgetLineCatalog.find(@issue, selected_line_id, user: User.current)
    if !line || commitment_number.empty?
      flash[:error] = commitment_number.empty? ? l(:amanat_flash_commitment_required) : l(:amanat_flash_budget_line_unavailable)
      redirect_to select_issue_amanat_destination_path(@issue)
      return
    end
    digest = params[:snapshot_digest].to_s
    unless params[:acknowledge] == '1' && digest.match?(/\A[0-9a-f]{64}\z/)
      raise RedmineAmanatMigration::StalePreview, l(:amanat_preview_confirmation_required)
    end
    engine = RedmineAmanatMigration::Engine.new(issue_id: @issue.id, user: User.current,
                                                budget_line_id: selected_line_id,
                                                commitment_number: commitment_number)
    result = engine.execute!(expected_digest: digest)
    migration_notice = l(:amanat_flash_migrated, id: result[:new_issue_id])
    refresh_notice = post_refresh_flash(result[:financial_refresh])
    if result.dig(:financial_refresh, :status) == :success
      flash[:notice] = "#{migration_notice} #{refresh_notice}"
    else
      flash[:warning] = "#{migration_notice} #{refresh_notice}"
    end
    redirect_to(dashboard_return_location(@issue) || edit_issue_path(result[:new_issue_id]))
  rescue RedmineAmanatMigration::Error => e
    flash[:error] = ERB::Util.html_escape(l(:amanat_flash_failed, message: e.message))
    redirect_to(dashboard_return_location(@issue) || issue_path(@issue))
  rescue ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout
    flash[:error] = l(:amanat_flash_busy)
    redirect_to(dashboard_return_location(@issue) || issue_path(@issue))
  rescue ActiveRecord::RecordNotUnique
    flash[:error] = l(:amanat_flash_duplicate)
    redirect_to(dashboard_return_location(@issue) || issue_path(@issue))
  rescue StandardError => e
    flash[:error] = ERB::Util.html_escape(unexpected_problem(e, 'migration'))
    redirect_to(dashboard_return_location(@issue) || issue_path(@issue))
  end

  # Each tab is a separate project-module page.
  def project_entry
    if User.current.allowed_to?(:view_amanat_migration_dashboard, @project)
      redirect_to project_amanat_migration_path(@project)
    elsif User.current.allowed_to?(:perform_amanat_migration, @project)
      redirect_to project_amanat_items_path(@project)
    else
      render_403
    end
  end

  def project_dashboard
    @amanat_section = :overview
    load_dashboard_positions(overview: true)
  end

  def project_financial
    @amanat_section = :financial
    load_dashboard_positions
    @positions = RedmineAmanatMigration::FinancialReports.with_referred_observed(@positions) if @positions.respond_to?(:map)
  end

  def project_financial_alerts
    @amanat_section = :financial_alerts
    load_dashboard_positions
    @positions = RedmineAmanatMigration::FinancialReports.with_referred_observed(@positions) if @positions.respond_to?(:map)
  end

  def project_statistics
    @amanat_section = :statistics
    load_dashboard_positions
    @positions = RedmineAmanatMigration::FinancialReports.with_item_stats(@positions) if @positions.respond_to?(:map)
  end

  def project_budget_links
    @amanat_section = :budget_links
    dashboard = RedmineAmanatMigration::ProjectDashboard.new(project: @project, user: User.current)
    @budget_link_groups = dashboard.budget_link_groups
  rescue StandardError => e
    render_error status: 500, message: unexpected_problem(e, 'project-budget-links')
  end

  def project_annual_reserves
    @amanat_section = :annual_reserves
    dashboard = RedmineAmanatMigration::ProjectDashboard.new(project: @project, user: User.current)
    @annual_reserves = dashboard.annual_reserves
  rescue StandardError => e
    render_error status: 500, message: unexpected_problem(e, 'project-annual-reserves')
  end

  def project_items
    @amanat_section = :items
    dashboard = RedmineAmanatMigration::ProjectDashboard.new(project: @project, user: User.current)
    @positions = dashboard.migration_positions
  rescue StandardError => e
    render_error status: 500, message: unexpected_problem(e, 'project-items')
  end

  def project_history
    @amanat_section = :history
    load_project_migration_history
  rescue StandardError => e
    render_error status: 500, message: unexpected_problem(e, 'project-history')
  end

  def position_detail
    @amanat_section = :position
    @page_heading = 'تفاصيل الترحيل'
    @page_description = 'اختيار البند المرحّل ومراجعة بنود العمل التابعة للموقف المالي.'
    @dashboard = RedmineAmanatMigration::ProjectDashboard.new(project: @project, user: User.current)
    @target_tracker_options = []
    @target_position_options = []
    @detail = @dashboard.position_detail(params[:position_id])
    return render_404 unless @detail

    @target_tracker_options = @dashboard.target_tracker_options(@detail[:position])
    @selected_target_tracker_id = params[:target_tracker_id].to_s
    unless @target_tracker_options.any? { |tracker| tracker.id.to_s == @selected_target_tracker_id }
      @selected_target_tracker_id = ''
    end
    @target_position_options = @selected_target_tracker_id.present? ?
      @dashboard.target_position_options(@detail[:position], target_tracker_id: @selected_target_tracker_id) : []
    @selected_target_position_id = params[:target_position_id].to_s
    @selected_target_position = @target_position_options.find { |option| option[:id].to_s == @selected_target_position_id } if @selected_target_position_id.present?
    @can_migrate = User.current.allowed_to?(:perform_amanat_migration, @project)
  rescue RedmineAmanatMigration::ConfigurationError => e
    @dashboard_error = e.message
    render :position_detail, status: :unprocessable_entity
  rescue StandardError => e
    render_error status: 500, message: unexpected_problem(e, 'position-detail')
  end

  # Rebuild the saved 184 summary using the unified My Rules calculator, then
  # rebuild its linked annual reserve (212) when it is the configured parent.
  def refresh_position
    position = visible_position(params[:position_id])
    return render_404 unless position

    refresh_financial_issue!(position, 'حساب الموقف المالي جديد 1')
    reserve = position.parent
    updated_reserve = nil
    if reserve && reserve.tracker_id.to_i == RedmineMyRules::Configuration.id(:trackers, :tender_annual_reserve)
      refresh_financial_issue!(reserve, 'حساب المخصص السنوي الاجمالي')
      updated_reserve = reserve
    end
    Rails.logger.info("[redmine_amanat_migration][dashboard] position_refresh project_id=#{@project.id} position_id=#{position.id} reserve_id=#{reserve&.id.inspect} user_id=#{User.current.id}")
    flash[:notice] = "تم تحديث والتحقق من ملخص موقف مالي الإدارة ##{position.id}" + (updated_reserve ? " والمخصص السنوي ##{updated_reserve.id}." : '.')
    if params[:return_to].to_s == 'overview'
      redirect_to project_amanat_migration_path(@project)
    else
      redirect_to project_amanat_position_path(@project, position, target_position_id: params[:target_position_id], target_tracker_id: params[:target_tracker_id])
    end
  rescue StandardError => e
    Rails.logger.error("[redmine_amanat_migration][dashboard] position_refresh_failed project_id=#{@project&.id} issue_id=#{params[:position_id]} class=#{e.class} message=#{e.message.inspect}")
    flash[:error] = "تعذر تحديث الموقف المالي. لم يتم تأكيد اكتمال التحديث: #{e.message}"
    redirect_back fallback_location: project_amanat_migration_path(@project)
  end

  def refresh_all_positions
    tracker_id = RedmineMyRules::Configuration.id(:trackers, :tender_financial_position)
    positions = Issue.visible(User.current).where(project_id: @project.id, tracker_id: tracker_id).order(:id).to_a
    if positions.empty?
      flash[:warning] = 'لا توجد مواقف مالية ظاهرة في هذا المشروع لإعادة احتسابها.'
      return redirect_to project_amanat_migration_path(@project)
    end
    updated_ids = []
    failures = []
    reserves = {}

    positions.each do |position|
      begin
        refresh_financial_issue!(position, 'حساب الموقف المالي جديد 1')
        updated_ids << position.id
        reserve = position.parent
        if reserve && reserve.tracker_id.to_i == RedmineMyRules::Configuration.id(:trackers, :tender_annual_reserve)
          reserves[reserve.id] = reserve
        end
      rescue StandardError => e
        failures << "##{position.id}: #{e.message}"
        Rails.logger.error("[redmine_amanat_migration][dashboard] overview_position_refresh_failed project_id=#{@project.id} position_id=#{position.id} class=#{e.class} message=#{e.message.inspect} user_id=#{User.current.id}")
      end
    end

    reserve_failures = []
    reserves.each_value do |reserve|
      begin
        refresh_financial_issue!(reserve, 'حساب المخصص السنوي الاجمالي')
      rescue StandardError => e
        reserve_failures << "##{reserve.id}: #{e.message}"
        Rails.logger.error("[redmine_amanat_migration][dashboard] overview_reserve_refresh_failed project_id=#{@project.id} reserve_id=#{reserve.id} class=#{e.class} message=#{e.message.inspect} user_id=#{User.current.id}")
      end
    end

    Rails.logger.info("[redmine_amanat_migration][dashboard] overview_refresh project_id=#{@project.id} positions=#{positions.length} updated=#{updated_ids.length} reserves=#{reserves.length} position_failures=#{failures.length} reserve_failures=#{reserve_failures.length} user_id=#{User.current.id}")
    if failures.empty? && reserve_failures.empty?
      flash[:notice] = "اكتمل تحديث جميع المواقف المالية: #{updated_ids.length} موقفاً و#{reserves.length} مخصصاً سنوياً، مع التحقق من الحفظ."
    elsif updated_ids.empty? && reserves.empty?
      flash[:error] = "تعذر تحديث المواقف المالية. #{failures.first(8).join('؛ ')}"
    else
      flash[:warning] = "اكتمل التحديث جزئياً: تم تحديث #{updated_ids.length} من أصل #{positions.length} موقفاً و#{reserves.length - reserve_failures.length} مخصص سنوي. الإخفاقات: #{(failures + reserve_failures).first(8).join('؛ ')}"
    end
    redirect_to project_amanat_migration_path(@project)
  rescue StandardError => e
    Rails.logger.error("[redmine_amanat_migration][dashboard] overview_refresh_failed project_id=#{@project&.id} class=#{e.class} message=#{e.message.inspect} user_id=#{User.current.id}")
    flash[:error] = "تعذر إكمال تحديث المواقف المالية: #{e.message}"
    redirect_to project_amanat_migration_path(@project)
  end

  # Refresh a source work item through the unified My Rules financial refresh
  # service, then persist and verify its matching position and annual reserve.
  def refresh_work_item
    item = Issue.visible(User.current).where(project_id: @project.id).find_by(id: params[:issue_id])
    return render_404 unless item
    position = visible_position(params[:position_id])
    return render_404 unless position

    detail = RedmineAmanatMigration::ProjectDashboard.new(project: @project, user: User.current).position_detail(position.id)
    belongs_to_position = detail && detail[:items].any? do |row|
      row[:issue].id == item.id || row[:companies].any? { |company| company[:issue].id == item.id || company[:payments].any? { |payment| payment.id == item.id } } ||
        row[:migrated_issue]&.id == item.id || row[:migrated_companies].any? { |company| company[:issue].id == item.id || company[:payments].any? { |payment| payment.id == item.id } }
    end
    return render_404 unless belongs_to_position

    refresh_result = RedmineMyRules::Services::TenderFinancialRefresh.call(item)
    position.reload
    refresh_financial_issue!(position, 'حساب الموقف المالي جديد 1')
    reserve = position.parent
    if reserve && reserve.tracker_id.to_i == RedmineMyRules::Configuration.id(:trackers, :tender_annual_reserve)
      refresh_financial_issue!(reserve, 'حساب المخصص السنوي الاجمالي')
    end
    Rails.logger.info("[redmine_amanat_migration][dashboard] work_item_refresh project_id=#{@project.id} position_id=#{position.id} issue_id=#{item.id} service_result=#{refresh_result.inspect} reserve_id=#{reserve&.id.inspect} user_id=#{User.current.id}")
    detail_url = project_amanat_position_path(@project, position, target_position_id: params[:target_position_id], target_tracker_id: params[:target_tracker_id])
    service_details = item.instance_variable_get(RedmineMyRules::Services::TenderFinancialRefresh::RESULT_IVAR)
    service_status = service_details && service_details[:status]
    if service_status != :success
      explanation = service_details&.dig(:message) || "خدمة التحديث المالي لم تنفذ سلسلة الشركة/الدفعات (النتيجة: #{refresh_result})."
      flash[:warning] = "#{explanation} أعيد حساب ملخص موقف 184 ##{position.id}#{reserve ? " والمخصص 212 ##{reserve.id}" : ''} والتحقق من حفظهما."
    else
      flash[:notice] = "تم تحديث والتحقق من البند ##{item.id} وموقف 184 ##{position.id}#{reserve ? " والمخصص 212 ##{reserve.id}" : ''}."
    end
    redirect_to detail_url
  rescue StandardError => e
    Rails.logger.error("[redmine_amanat_migration][dashboard] work_item_refresh_failed project_id=#{@project&.id} issue_id=#{params[:issue_id]} position_id=#{params[:position_id]} class=#{e.class} message=#{e.message.inspect}")
    flash[:error] = "تعذر إكمال التحديث. راجع سجل العملية قبل إعادة المحاولة: #{e.message}"
    redirect_back fallback_location: project_amanat_migration_path(@project)
  end

  def audit_index
    @audit_issue_id = audit_integer(:issue_id)
    @runs, @next_run = audit_rows(
      'amanat_migration_runs',
      'id, source_issue_id, new_issue_id, scenario, user_id, created_at, CASE WHEN reversal_json IS NULL THEN 0 ELSE 1 END AS can_reverse',
      audit_integer(:before_run)
    )
    @reversals, @next_reversal = audit_rows(
      'amanat_migration_reversals',
      'id, original_run_id, source_issue_id, new_issue_id, reversed_by_user_id, reversed_at',
      audit_integer(:before_reversal)
    )
    ids = @runs.map { |row| row['user_id'] } + @reversals.map { |row| row['reversed_by_user_id'] }
    @audit_users = User.where(id: ids.uniq).index_by(&:id)
  rescue StandardError => e
    render_error status: 500, message: unexpected_problem(e, 'audit')
  end

  def reverse
    run_id = audit_integer(:id)
    raise RedmineAmanatMigration::Error, l(:amanat_audit_invalid_id) unless run_id

    result = RedmineAmanatMigration::Reversal.new(run_id: run_id, user: User.current).run!
    reversal_notice = l(:amanat_flash_reversed, id: result.fetch('run_id'))
    refresh_notice = post_refresh_flash(result['financial_refresh'])
    if result.dig('financial_refresh', :status) == :success
      flash[:notice] = "#{reversal_notice} #{refresh_notice}"
    else
      flash[:warning] = "#{reversal_notice} #{refresh_notice}"
    end
    redirect_to amanat_migration_audit_path
  rescue ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout
    flash[:error] = l(:amanat_flash_busy)
    redirect_to amanat_migration_audit_path
  rescue RedmineAmanatMigration::Error => e
    flash[:error] = ERB::Util.html_escape(l(:amanat_flash_reverse_failed, message: e.message))
    redirect_to amanat_migration_audit_path
  rescue StandardError => e
    flash[:error] = ERB::Util.html_escape(unexpected_problem(e, 'reversal'))
    redirect_to amanat_migration_audit_path
  end

  def audit_show
    id = audit_integer(:id)
    return render_404 unless id

    @run = Issue.connection.select_one("SELECT id, source_issue_id, new_issue_id, scenario, created_at, report_json FROM amanat_migration_runs WHERE id=#{Issue.connection.quote(id)}")
    return render_404 unless @run
    @report = JSON.parse(@run.fetch('report_json'))
  rescue StandardError => e
    render_error status: 500, message: unexpected_problem(e, 'audit-detail')
  end

  private

  def prepare_migration_preview_fields
    changes = [@summary[:old_item_changes], @summary[:new_item_changes],
               @summary[:old_item_fields_before], @summary[:new_item_fields_before]]
    @summary[:originals].each do |company|
      changes << company[:old_fields_after] << company[:old_fields_before]
      changes << company[:new_fields_after] << company[:new_fields_before]
      company[:payments].each { |payment| changes << payment[:field_changes] << payment[:fields_before] }
    end
    field_ids = changes.compact.flat_map(&:keys).filter_map do |key|
      Integer(key, exception: false) unless key.to_s == 'status_id'
    end.uniq
    @migration_preview_custom_fields = IssueCustomField.where(id: field_ids).index_by(&:id)
    @migration_preview_enumeration_labels = CustomFieldEnumeration.where(custom_field_id: field_ids)
      .pluck(:custom_field_id, :id, :name).each_with_object({}) do |(field_id, enumeration_id, name), labels|
        (labels[field_id.to_i] ||= {})[enumeration_id.to_i] = name
    end
  end

  def migration_preview_field_name(field_id)
    @migration_preview_custom_fields[Integer(field_id)]&.name || 'حقل مخصص'
  rescue ArgumentError, TypeError
    'حقل مخصص'
  end

  def migration_preview_field_value(field_id, value)
    return 'فارغ' if value.nil? || value.to_s.empty?

    field_id = Integer(field_id)
    field = @migration_preview_custom_fields[field_id]
    values = value.is_a?(Array) ? value : [value]
    enumerations = values.map do |stored|
      @migration_preview_enumeration_labels.dig(field_id, stored.to_s.to_i)
    end
    if enumerations.any?
      return values.each_with_index.map { |stored, index| enumerations[index] || stored.to_s }.join('، ')
    end

    # Format monetary decimal fields for readability, but leave integer fields
    # such as general/sub item numbers and commitment numbers unchanged.
    if field&.field_format == 'float'
      return helpers.number_with_delimiter(value.to_s, delimiter: ',') unless value.is_a?(Array)
    end
    values.map(&:to_s).join('، ')
  rescue ArgumentError, TypeError
    value.to_s
  end

  def load_dashboard_positions(overview: false)
    dashboard = RedmineAmanatMigration::ProjectDashboard.new(project: @project, user: User.current)
    @positions = overview ? dashboard.overview_positions : dashboard.positions
  rescue RedmineAmanatMigration::ConfigurationError => e
    @dashboard_error = e.message
    @positions = []
  rescue StandardError => e
    render_error status: 500, message: unexpected_problem(e, 'project-dashboard')
  end

  def load_project_migration_history
    @history_filters = {
      decision: params[:decision].to_s.strip,
      original: params[:original].to_s.strip,
      migrated: params[:migrated].to_s.strip
    }
    @history_groups = build_project_history_groups(recent_project_runs)
  end

  def build_project_history_groups(runs)
    parsed = runs.map do |row|
      report = begin
        JSON.parse(row['report_json'].presence || '{}')
      rescue JSON::ParserError
        {}
      end
      row.merge('report' => report)
    end
    ids = parsed.flat_map do |run|
      report = run['report']
      mapping = report['mapping'].is_a?(Hash) ? report['mapping'] : {}
      originals = Array(report['originals']).flat_map do |entry|
        company_id = entry['company_id'].to_i
        payment_ids = Array(entry['open_payment_ids']).map(&:to_i) + Array(entry['closed_payment_ids']).map(&:to_i)
        [company_id, mapping[company_id.to_s].to_i, *payment_ids]
      end
      [run['source_issue_id'].to_i, run['new_issue_id'].to_i, *originals]
    end.reject(&:zero?).uniq
    issues = Issue.visible(User.current).where(project_id: @project.id, id: ids).includes(:tracker).index_by(&:id)
    number_field_ids = RedmineAmanatMigration::FieldIds.numbers.first(2)
    number_fields = IssueCustomField.where(id: number_field_ids).index_by(&:id)
    migrated_number_values = CustomValue.where(customized_type: 'Issue', customized_id: ids,
                                                custom_field_id: number_field_ids)
                                          .pluck(:customized_id, :custom_field_id, :value)
                                          .each_with_object({}) do |(issue_id, field_id, value), result|
      (result[issue_id.to_i] ||= {})[field_id.to_i] = value
    end
    users = User.where(id: parsed.map { |run| run['user_id'].to_i }.uniq).index_by(&:id)
    decision_field_id = history_decision_field_id
    decision_values = if decision_field_id
                        CustomValue.where(customized_type: 'Issue', customized_id: parsed.map { |run| run['source_issue_id'].to_i }.uniq,
                                          custom_field_id: decision_field_id).pluck(:customized_id, :value).to_h
                      else
                        {}
                      end

    records = parsed.flat_map do |run|
      report = run['report']
      source_id = run['source_issue_id'].to_i
      decision = report['decision_number'].to_s
      if decision.empty? && decision_field_id
        decision = decision_values[source_id].to_s
      end
      mapping = report['mapping'].is_a?(Hash) ? report['mapping'] : {}
      pairs = [[source_id, run['new_issue_id'].to_i, 'البند الرئيسي']]
      moved_payments = Array(report['moved_payment_ids']).map(&:to_i)
      Array(report['originals']).each do |entry|
        old_company = entry['company_id'].to_i
        new_company = mapping[old_company.to_s].to_i
        pairs << [old_company, new_company, 'الشركة'] if old_company.positive? && new_company.positive?
        (Array(entry['open_payment_ids']) + Array(entry['closed_payment_ids'])).map(&:to_i).each do |payment_id|
          next if report.key?('moved_payment_ids') && !moved_payments.include?(payment_id)

          pairs << [payment_id, payment_id, 'الدفعة']
        end
      end
      pairs.filter_map do |old_id, new_id, kind|
        original = issues[old_id]
        migrated = issues[new_id]
        next unless original || migrated

        migrated_budget_numbers = if migrated
                                    number_field_ids.map do |field_id|
                                      history_display_number(number_fields[field_id], migrated_number_values.dig(migrated.id, field_id))
                                    end.join(' / ')
                                  end

        { decision: decision.presence || 'بدون رقم قرار', subject: issues[source_id]&.subject || 'موضوع غير متاح',
          group_key: [decision.presence || "no-decision-#{source_id}", issues[source_id]&.subject.to_s],
          kind: kind, original: original, migrated: migrated, migrated_budget_numbers: migrated_budget_numbers,
          run: run, user: users[run['user_id'].to_i] }
      end
    end
    records.group_by { |record| record[:group_key] }.map do |key, items|
      { decision: items.first[:decision], subject: items.first[:subject], key: key,
        items: items.sort_by { |item| [item[:run]['created_at'].to_s, item[:original]&.id || 0] } }
    end.sort_by { |group| group[:items].map { |item| item[:run]['created_at'].to_s }.max.to_s }.reverse
  end

  def history_display_number(field, stored_value)
    value = stored_value.to_s
    return '—' if value.empty?
    return value unless field&.respond_to?(:possible_values_options)

    option = Array(field.possible_values_options).find do |entry|
      key = entry.is_a?(Array) ? entry[1] : entry
      key.to_s == value
    end
    option ? (option.is_a?(Array) ? option[0].to_s : option.to_s) : value
  end

  def history_decision_field_id
    configured = RedmineAmanatMigration::Configuration.options['amanat_decision_field_id'].to_i
    return configured if configured.positive? && IssueCustomField.exists?(id: configured)

    matches = IssueCustomField.all.select do |field|
      RedmineAmanatMigration::Configuration.normalize_status_name(field.name) ==
        RedmineAmanatMigration::Configuration.normalize_status_name('رقم القرار')
    end
    matches.one? ? matches.first.id : nil
  rescue StandardError
    nil
  end

  def find_amanat_project_and_authorize
    @project = Project.find(params[:project_id])
    return render_404 unless @project.visible?
    return render_403 unless @project.module_enabled?('amanat_migration')
    allowed = if action_name == 'project_entry'
                User.current.allowed_to?(:view_amanat_migration_dashboard, @project) ||
                  User.current.allowed_to?(:perform_amanat_migration, @project)
              elsif action_name == 'refresh_position'
                User.current.allowed_to?(:view_amanat_migration_dashboard, @project) ||
                  User.current.allowed_to?(:perform_amanat_migration, @project)
              elsif %w[project_dashboard project_financial project_financial_alerts project_statistics project_budget_links project_annual_reserves refresh_all_positions].include?(action_name)
                User.current.allowed_to?(:view_amanat_migration_dashboard, @project)
              else
                User.current.allowed_to?(:perform_amanat_migration, @project)
              end
    return render_403 unless allowed
  rescue ActiveRecord::RecordNotFound
    render_404
  end

  def require_amanat_refresh_permission
    permission_allowed = if action_name == 'refresh_work_item'
                           User.current.allowed_to?(:perform_amanat_migration, @project)
                         elsif action_name == 'refresh_position'
                           User.current.allowed_to?(:view_amanat_migration_dashboard, @project) ||
                             User.current.allowed_to?(:perform_amanat_migration, @project)
                         else
                           User.current.allowed_to?(:view_amanat_migration_dashboard, @project)
                         end
    allowed = permission_allowed && User.current.allowed_to?(:edit_issues, @project)
    render_403 unless allowed
  end

  def visible_position(id)
    Issue.visible(User.current).where(project_id: @project.id, tracker_id: RedmineMyRules::Configuration.id(:trackers, :tender_financial_position))
         .find_by(id: id)
  end

  def dashboard_return_location(source_issue)
    position_id = params[:dashboard_position_id].to_s
    return unless position_id.match?(/\A[1-9]\d*\z/) && source_issue&.project

    project = source_issue.project
    return unless project.module_enabled?('amanat_migration') && User.current.allowed_to?(:view_amanat_migration_dashboard, project)

    position = visible_position(position_id)
    return unless position

    target_id = params[:dashboard_target_position_id].to_s
    target_id = nil unless target_id.match?(/\A[1-9]\d*\z/)
    tracker_id = params[:dashboard_target_tracker_id].to_s
    tracker_id = nil unless tracker_id.match?(/\A[1-9]\d*\z/)
    project_amanat_position_path(project, position, target_position_id: target_id, target_tracker_id: tracker_id)
  end

  def refresh_financial_issue!(issue, handler)
    raise RedmineAmanatMigration::Error, "القواعد المالية لا تدعم Tracker ##{issue.tracker_id}" unless RedmineMyRules::Services::FinancialPositionCalculator.handles?(handler)

    RedmineMyRules::Services::FinancialPositionCalculator.call(issue, handler, persist: true)
    issue.update_column(:updated_on, Time.current)
    issue.reload
  end

  def recent_project_runs
    return [] unless Issue.connection.data_source_exists?('amanat_migration_runs')

    source_ids = Issue.visible(User.current).where(project_id: @project.id).select(:id)
    target_ids = source_ids
    db = Issue.connection
    conditions = ["runs.source_issue_id IN (#{source_ids.to_sql})"]
    original_query = history_issue_search(@history_filters[:original])
    migrated_query = history_issue_search(@history_filters[:migrated])
    conditions << "runs.source_issue_id IN (#{original_query.to_sql})" if original_query
    conditions << "runs.new_issue_id IN (#{migrated_query.to_sql})" if migrated_query
    decision = @history_filters[:decision]
    if decision.present?
      field_id = history_decision_field_id
      return [] unless field_id

      decision_issue_ids = CustomValue.where(customized_type: 'Issue', custom_field_id: field_id)
                                      .where('value LIKE ?', "%#{Issue.sanitize_sql_like(decision)}%")
                                      .select(:customized_id)
      conditions << "(runs.source_issue_id IN (#{decision_issue_ids.to_sql}) OR runs.report_json LIKE #{db.quote("%#{Issue.sanitize_sql_like(decision)}%")})"
    end
    db.select_all(
      "SELECT runs.id, runs.source_issue_id, runs.new_issue_id, runs.scenario, runs.user_id, runs.created_at, runs.report_json " \
      "FROM #{db.quote_table_name('amanat_migration_runs')} runs " \
      "WHERE #{conditions.join(' AND ')} ORDER BY runs.id DESC"
    ).to_a
  end

  def history_issue_search(term)
    return nil if term.blank?

    scope = Issue.visible(User.current).where(project_id: @project.id).joins(:tracker)
    escaped = "%#{Issue.sanitize_sql_like(term)}%"
    if term.match?(/\A\d+\z/)
      scope.where('issues.id = :number OR issues.tracker_id = :number OR issues.subject LIKE :term OR trackers.name LIKE :term',
                  number: term.to_i, term: escaped).select(:id)
    else
      scope.where('issues.subject LIKE :term OR trackers.name LIKE :term', term: escaped).select(:id)
    end
  end

  def post_refresh_flash(refresh)
    return 'اكتملت العملية، لكن لم يصل تقرير التحديث المالي؛ راجع سجل [post_refresh].' unless refresh

    statuses = Array(refresh[:results] || refresh['results']).map do |row|
      "##{row[:issue_id] || row['issue_id']}: #{row[:status] || row['status']}"
    end
    if (refresh[:status] || refresh['status']).to_s == 'success'
      "تم تحديث المجاميع المالية بعد العملية والتحقق منها (#{statuses.join('، ')})."
    else
      explanations = Array(refresh[:results] || refresh['results']).filter_map { |row| row[:message] || row['message'] }.uniq
      "اكتملت العملية، لكن لم يكتمل تحديث كل الملخصات المالية. النتائج: #{statuses.join('، ')}. #{explanations.join('؛ ')} راجع سجل [post_refresh]."
    end
  end

  def budget_line_options
    RedmineAmanatMigration::BudgetLineCatalog.entries(@issue, user: User.current)
  end

  def render_budget_line_setup_needed
    @configuration_problem = 'لا توجد بنود أمانات في هذا المشروع تحتوي رقمي البند العام والفرعي. تأكد من تفعيل Trackers الأمانات وإدخال الرقمين على بنودها أولاً.'
    render :setup_needed, status: :unprocessable_entity
  end

  def unexpected_problem(error, operation)
    reference = request.request_id
    RedmineAmanatMigration::SaveFeedback.report_unexpected(error, operation: operation, reference: reference)
    l(:amanat_unexpected_problem, reference: reference)
  end

  def audit_integer(key)
    value = Integer(params[key].to_s, 10, exception: false)
    value if value && value.between?(1, 2**63 - 1)
  end

  def audit_rows(table, columns, before)
    connection = Issue.connection
    return [[], nil] unless connection.data_source_exists?(table)

    filters = []
    if @audit_issue_id
      issue_id = connection.quote(@audit_issue_id)
      filters << "(source_issue_id=#{issue_id} OR new_issue_id=#{issue_id})"
    end
    filters << "id < #{connection.quote(before)}" if before
    where = filters.empty? ? '' : "WHERE #{filters.join(' AND ')}"
    sql = "SELECT #{columns} FROM #{connection.quote_table_name(table)} #{where} ORDER BY id DESC LIMIT 101"
    rows = connection.select_all(sql).to_a
    next_page = rows.length > 100
    rows.pop if next_page
    [rows, next_page ? rows.last.fetch('id') : nil]
  end

  def find_item_and_check_access
    @issue = Issue.find(params[:issue_id])
    @project = @issue.project
    unless @issue.visible? && RedmineAmanatMigration::Configuration.role_allowed?(User.current, @project)
      render_403
      return
    end
    unless RedmineAmanatMigration::Configuration.eligible_item?(@issue)
      render_error status: 422, message: l(:amanat_item_ineligible)
      return
    end
  rescue ActiveRecord::RecordNotFound
    render_404
  rescue RedmineAmanatMigration::Error => e
    render_error status: 422, message: e.message
  rescue StandardError => e
    render_error status: 500, message: unexpected_problem(e, 'access-check')
  end

  def require_admin_for_audit
    render_403 unless User.current.admin?
  end
end

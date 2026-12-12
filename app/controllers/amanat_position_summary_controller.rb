# frozen_string_literal: true

# Per-position table: every item with its stored values and the actual values
# rebuilt from its companies and payments, and an update button only where
# the two differ. Reading needs permission to view issues of the project;
# updating needs permission to edit them.
class AmanatPositionSummaryController < ApplicationController
  before_action :require_login
  before_action :find_project_and_position

  FINANCIAL_MODULES = %w[tenders advances direct_purchase].freeze

  def index
    @summary = RedmineAmanatMigration::PositionSummary.new(project: @project, user: User.current, position: @position).call
    @can_update = User.current.allowed_to?(:edit_issues, @project)
  rescue StandardError => e
    Rails.logger.error("[redmine_amanat_migration][position_summary] failed position_id=#{@position&.id} #{e.class}: #{e.message}")
    render_error status: 500, message: 'تعذر عرض جدول بنود الموقف. راجع سجل Redmine.'
  end

  def refresh
    return render_403 unless User.current.allowed_to?(:edit_issues, @project)

    trust = RedmineMyRules::Configuration.tender_tracker_ids(:trust).include?(@position.custom_field_value(448).to_i)
    scope = RedmineMyRules::Services::TenderFinancialRefresh.position_item_scope(@position, trust)
    item = scope.visible(User.current).find_by(id: params[:item_id])
    return render_404 unless item

    result = RedmineMyRules::Services::ItemRebuild.call(item)
    if result[:ok]
      flash[:notice] = "تم تحديث البند ##{item.id} من شركاته ودفعاته، ثم الموقف ##{@position.id} والمخصص السنوي (#{result[:runs]} خطوة)."
    else
      flash[:error] = "تعذر تحديث البند ##{item.id}؛ تُراجعت كل خطوات التحديث. توقف عند ##{result[:failed_issue_id]} " \
                      "(#{result[:failed_status]}). #{result[:message]}".strip
    end
    Rails.logger.info("[redmine_amanat_migration][position_summary] refresh position_id=#{@position.id} item_id=#{item.id} result=#{result.inspect}")
    redirect_to project_amanat_position_summary_path(@project, @position)
  rescue StandardError => e
    Rails.logger.error("[redmine_amanat_migration][position_summary] refresh_failed item_id=#{params[:item_id]} #{e.class}: #{e.message}")
    flash[:error] = "تعذر تحديث البند. لم يتغير شيء: #{e.message}"
    redirect_to project_amanat_position_summary_path(@project, @position)
  end

  private

  def find_project_and_position
    @project = Project.find(params[:project_id])
    return render_404 unless @project.visible?
    return render_403 unless FINANCIAL_MODULES.any? { |name| @project.module_enabled?(name) }
    return render_403 unless User.current.allowed_to?(:view_issues, @project)

    @position = Issue.visible(User.current).where(project_id: @project.id,
                                                  tracker_id: RedmineMyRules::Configuration.id(:trackers, :tender_financial_position))
                     .find_by(id: params[:position_id])
    render_404 unless @position
  end
end

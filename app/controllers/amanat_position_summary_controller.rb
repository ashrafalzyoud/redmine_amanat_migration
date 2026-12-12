# frozen_string_literal: true

# Per-position table: every item with its stored values and the actual values
# rebuilt from its companies and payments, and an update button only where
# the two differ. Reading needs permission to view issues of the project;
# updating needs permission to edit them.
class AmanatPositionSummaryController < ApplicationController
  before_action :require_login
  before_action :find_project_and_position, except: :refresh_positions
  before_action :find_project, only: :refresh_positions

  FINANCIAL_MODULES = %w[tenders advances direct_purchase].freeze

  def index
    @summary = RedmineAmanatMigration::PositionSummary.new(project: @project, user: User.current, position: @position).call
    @status = RedmineAmanatMigration::PositionSummary.status_for(@summary)
    @can_update = User.current.allowed_to?(:edit_issues, @project)
  rescue StandardError => e
    Rails.logger.error("[redmine_amanat_migration][position_summary] failed position_id=#{@position&.id} #{e.class}: #{e.message}")
    render_error status: 500, message: 'تعذر عرض جدول بنود الموقف. راجع سجل Redmine.'
  end

  MAX_BULK = 50

  # Updates every listed position of this project (all its differing items,
  # then the position and the reserve). Used by «تحديث الكل».
  def refresh_positions
    return render_403 unless User.current.allowed_to?(:edit_issues, @project)

    ids = Array(params[:position_ids]).map(&:to_i).reject(&:zero?).uniq.first(MAX_BULK)
    positions = Issue.visible(User.current).where(project_id: @project.id, id: ids,
                                                  tracker_id: RedmineMyRules::Configuration.id(:trackers, :tender_financial_position))
                     .order(:id).to_a
    done = 0
    items = 0
    failures = []
    blocked = []
    positions.each do |position|
      result = RedmineAmanatMigration::PositionSummary.new(project: @project, user: User.current, position: position).call
      status = RedmineAmanatMigration::PositionSummary.status_for(result)
      next unless status.needs_update

      if status.blocked?
        blocked << "##{position.id}: #{status.blocked_reason}"
        next
      end

      outcome = RedmineAmanatMigration::PositionSummary.refresh!(result, status)
      items += outcome[:items].to_i
      if outcome[:ok]
        done += 1
      else
        failures << "##{position.id}: #{outcome[:message]}".strip
      end
    end
    flash[:notice] = "تم تحديث #{done} موقفاً (#{items} بنداً أُعيد بناؤه)." if done.positive? || failures.empty?
    flash[:warning] = "لم يُحدَّث #{blocked.size} موقفاً لأنه يحتاج مراجعة: #{blocked.first(3).join(' | ')}" if blocked.any?
    flash[:error] = "تعذر تحديث #{failures.size} موقفاً وتُراجعت خطواتها: #{failures.first(5).join(' | ')}" if failures.any?
    redirect_to bulk_return_path(positions.first)
  rescue StandardError => e
    Rails.logger.error("[redmine_amanat_migration][position_summary] bulk_refresh_failed #{e.class}: #{e.message}")
    flash[:error] = "تعذر تنفيذ التحديث: #{e.message}"
    redirect_to bulk_return_path(nil)
  end

  def refresh
    return render_403 unless User.current.allowed_to?(:edit_issues, @project)

    trust = RedmineMyRules::Configuration.tender_tracker_ids(:trust).include?(@position.custom_field_value(448).to_i)
    scope = RedmineMyRules::Services::TenderFinancialRefresh.position_item_scope(@position, trust)
    item = scope.visible(User.current).find_by(id: params[:item_id])
    return render_404 unless item

    summary = RedmineAmanatMigration::PositionSummary.new(project: @project, user: User.current, position: @position).call
    status = RedmineAmanatMigration::PositionSummary.status_for(summary)
    if status.blocked?
      flash[:error] = "لم يُنفَّذ التحديث: #{status.blocked_reason}"
      return redirect_to(project_amanat_position_summary_path(@project, @position))
    end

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

  def bulk_return_path(position)
    if params[:return_to].to_s == 'reconcile' && User.current.admin?
      amanat_reconcile_path(run: 1, project_ids: [@project.id])
    elsif params[:return_to].to_s == 'summary' && position
      project_amanat_position_summary_path(@project, position)
    else
      project_amanat_financial_alerts_path(@project)
    end
  end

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

  def find_project
    @project = Project.find(params[:project_id])
    return render_404 unless @project.visible?
    return render_403 unless FINANCIAL_MODULES.any? { |name| @project.module_enabled?(name) }

    render_403 unless User.current.allowed_to?(:view_issues, @project)
  end
end

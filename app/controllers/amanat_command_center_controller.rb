# frozen_string_literal: true
require 'bigdecimal'
class AmanatCommandCenterController < ApplicationController
  before_action :require_admin

  def index
    tracker = RedmineMyRules::Configuration.id(:trackers, :tender_financial_position)
    scope = Issue.where(tracker_id: tracker)
    @projects = Project.where(id: scope.select(:project_id)).order(:name).pluck(:name, :id)
    @project_id = params[:project_id].to_i
    scope = scope.where(project_id: @project_id) if @project_id.positive?
    @count = scope.count
    @negative = CustomValue.where(customized_type: 'Issue', customized_id: scope.select(:id), custom_field_id: 468)
                           .where("CAST(NULLIF(value, '') AS DECIMAL(20,3)) < 0").distinct.count(:customized_id)
    @totals = RedmineMyRules::Services::CustomValueSum.call_many(scope: scope, field_ids: [454, 456, 458, 459, 460, 468, 488])
    runner = RedmineMyRules::WorkflowRunner
    @rules = runner::MANIFEST.flat_map do |workflow|
      workflow.fetch('events', {}).map do |event, path|
        source = runner::SCRIPT_SOURCES.fetch(File.join(runner::ROOT, path))
        fields = source.scan(/(?:custom_field_value|custom_value_for)\s*\(\s*(\d+)\s*\)/).flatten.map(&:to_i).uniq.sort
        [workflow.fetch('name'), event, runner.script_topic(workflow, path), runner.script_enabled?(workflow, path), fields]
      end
    end
    @shared_fields = @rules.flat_map(&:last).tally.select { |_id, count| count > 1 }

    @page = params[:page].to_i.clamp(1, 10000)
    @rows = scope.order(:id).offset((@page - 1) * 50).limit(51).to_a
    @next_page = @rows.size > 50
    @rows = @rows.first(50)
    @field_ids = [454, 456, 468, 448, 541]
    @values = CustomValue.where(customized_type: 'Issue', customized_id: @rows.map(&:id), custom_field_id: @field_ids)
                         .order(:id).group_by(&:customized_id).transform_values { |rows| rows.index_by(&:custom_field_id) }
    @position = @rows.find { |issue| issue.id == params[:position_id].to_i }
    raw = params[:amount].to_s
    @amount = BigDecimal(raw) if raw.match?(/\A\d{1,15}(\.\d{1,3})?\z/)
    if @position && @amount
      remaining = @values.fetch(@position.id, {}).fetch(468, nil)&.value.to_s
      @after = BigDecimal(remaining) - @amount if remaining.match?(/\A-?\d+(\.\d+)?\z/)
    end
  end
end

# frozen_string_literal: true
require 'bigdecimal'
class AmanatFinancialControlController < ApplicationController
  before_action :require_admin
  def index
    @positions = Issue.where(tracker_id: RedmineMyRules::Configuration.id(:trackers, :tender_financial_position)).order(:id)
    @position = @positions.find_by(id: params[:position_id]) if params[:position_id].present?
    return unless @position
    type = @position.custom_field_value(448).to_i
    scope = Issue.where(project_id: @position.project_id, tracker_id: type)
    if RedmineMyRules::Configuration.tender_tracker_ids(:trust).include?(type)
      scope = scope.joins(:custom_values).where(custom_values: {custom_field_id: 541, value: @position.custom_field_value(541).to_i.to_s})
    end
    roles = RedmineMyRules::Services::TenderFinancialRefresh::SUMMARY_FIELDS
    ids = roles.keys.to_h { |role| [role, RedmineMyRules::Configuration.tender_field_id(role)] }
    sums = RedmineMyRules::Services::CustomValueSum.call_many(scope: scope, field_ids: ids.values)
    @checks = roles.map do |role, field_id|
      actual = @position.custom_field_value(field_id).to_s.to_d.round(3)
      expected = sums.fetch(ids.fetch(role), 0).to_d.round(3)
      [role, actual, expected, (expected - actual).round(3)]
    end
    @count = scope.distinct.count(:id)
  end
end

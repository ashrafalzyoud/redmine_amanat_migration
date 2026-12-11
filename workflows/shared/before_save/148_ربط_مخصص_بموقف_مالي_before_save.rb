position_tracker_id = RedmineMyRules::Configuration.id(:trackers, :tender_financial_position)
reserve_tracker_id = RedmineMyRules::Configuration.id(:trackers, :tender_annual_reserve)
if project.present? &&
   tracker_id == position_tracker_id &&
   parent_id.blank?

  arr1 = RedmineMyRules::Configuration.tender_tracker_ids(:trust)
  dep_cf = custom_field_value(RedmineMyRules::Configuration.id(:fields, :tender_tracker_type)).to_i

  if arr1.include?(dep_cf)
    dep_cf_value   = custom_field_value(RedmineMyRules::Configuration.id(:fields, :trust_annual_bucket))
    child_cf_value = custom_field_value(RedmineMyRules::Configuration.id(:fields, :tender_annual_bucket))

    if dep_cf_value.present? && child_cf_value.present?
      dep_issue = Issue.joins(:custom_values)
                       .where(tracker_id: reserve_tracker_id,
                              custom_values: { custom_field_id: RedmineMyRules::Configuration.id(:fields, :trust_annual_bucket), value: dep_cf_value })
                       .where.not(project_id: project_id)
                       .first

      self.parent_id = dep_issue.id if dep_issue
    end
  else
    child_cf_value = custom_field_value(563)

    if child_cf_value.present?
      parent_issue = Issue.joins(:custom_values)
                          .where(tracker_id: reserve_tracker_id,
                                 custom_values: { custom_field_id: RedmineMyRules::Configuration.id(:fields, :tender_annual_bucket), value: child_cf_value })
                          .where.not(project_id: project_id)
                          .first

      self.parent_id = parent_issue.id if parent_issue
    end
  end
end

if tracker_id == 212 
n = @issue.custom_field_value(448).to_i
  field_id = if RedmineMyRules::Configuration.tender_tracker_ids(:trust).include?(n)
               564
             else
               563
             end
  current_value = custom_field_value(field_id)
  previous_value = custom_value_for(field_id).try(&:value_was)

  # Query only when this key changes. `exists?` avoids loading every budget key
  # into Ruby and checks the database directly, while excluding the current issue.
  if current_value != previous_value
    duplicate_exists = CustomValue.joins('INNER JOIN issues ON issues.id = custom_values.customized_id')
                                  .where(customized_type: 'Issue', custom_field_id: field_id, value: current_value)
                                  .where(issues: { tracker_id: 212 })
                                  .where.not(customized_id: id)
                                  .exists?
    errors.add(:base, 'بند التسديد موجود') if duplicate_exists
  end
end

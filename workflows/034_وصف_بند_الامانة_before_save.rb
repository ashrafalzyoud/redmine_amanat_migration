if tracker_id != 212 && @issue.custom_field_value(541).present?
xxx = @issue.custom_field_value(541).to_i
self.custom_field_values = { 559=> Issue.joins(:custom_values).where(tracker_id: 212,custom_values: {custom_field_id: 541, value:xxx}).first.try(:custom_field_value, 559).to_s }
end

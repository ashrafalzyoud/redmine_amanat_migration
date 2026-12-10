if [161,128].include?(self.tracker_id) && @issue.parent&.parent&.custom_field_value(541).present?
self.custom_field_values = {'593' => @issue.parent&.parent&.custom_field_value(541).to_i}
else
self.custom_field_values = {'593' => @issue.parent&.parent&.tracker_id}
end

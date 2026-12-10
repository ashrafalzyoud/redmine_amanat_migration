if [121,122,123,124, 232, 233, 234, 235].exclude?(self.tracker_id) && @issue.parent&.custom_field_value(7).present?
self.custom_field_values = {'7' => @issue.parent&.custom_field_value(7).to_i}
end
if [121,122,123,124, 232, 233, 234, 235].exclude?(self.tracker_id) && @issue.parent&.custom_field_value(9).present?
self.custom_field_values = {'9' => @issue.parent&.custom_field_value(9).to_s}
end
if [121,122,123,124, 232, 233, 234, 235].exclude?(self.tracker_id) && @issue.parent&.custom_field_value(8).present?
self.custom_field_values = {'8' => @issue.parent&.custom_field_value(8).to_s}
end
if [121,122,123,124, 232, 233, 234, 235].exclude?(self.tracker_id) && @issue.parent&.custom_field_value(10).present?
self.custom_field_values = {'10' => @issue.parent&.custom_field_value(10).to_s}
end
if [126,128,159,161,162].include?(self.tracker_id) && @issue.parent&.custom_field_value(539).present?
self.custom_field_values = {'539' => @issue.parent&.custom_field_value(539).to_s}

end
if [126,128,159,161,162].include?(self.tracker_id) && ( @issue.parent&.custom_field_value(536).present? || @issue.parent&.custom_field_value(536).blank?)
self.custom_field_values = {'536' => @issue.parent&.custom_field_value(536).to_s}

end
if [126,128,159,161,162].include?(self.tracker_id) &&  ( @issue.parent&.custom_field_value(537).present?  || @issue.parent&.custom_field_value(537).blank?)
self.custom_field_values = {'537' => @issue.parent&.custom_field_value(537).to_s}

end
if [126,128,159,161,162].include?(self.tracker_id) && (@issue.parent&.custom_field_value(418).present?  || @issue.parent&.custom_field_value(418).blank?)
self.custom_field_values = {'418' => @issue.parent&.custom_field_value(418).to_s}

end
if [126,128,159,161,162].include?(self.tracker_id) && (@issue.parent&.custom_field_value(559).present?  || @issue.parent&.custom_field_value(559).blank?)
self.custom_field_values = {'559' => @issue.parent&.custom_field_value(559).to_s}

end
if [128,126].include?(self.tracker_id) && @issue.parent&.custom_field_value(227).present?
self.custom_field_values = {'227' => @issue.parent&.custom_field_value(227).to_s}

end

if [128,126].include?(self.tracker_id) && @issue.parent&.custom_field_value(402).present?
self.custom_field_values = {'402' => @issue.parent&.custom_field_value(402).to_s}

end

abd1 = (@issue.parent&.custom_field_value(293) || 0).to_f if tracker_id == 128 && @issue.parent
abd2 = (@issue.parent&.parent&.custom_field_value(293) || 0).to_f if tracker_id == 128 && @issue.parent
abd3 = (@issue.root&.custom_field_value(293) || 0).to_f if tracker_id == 128
abd4 = (@issue.parent&.custom_field_value(293) || 0).to_f if tracker_id == 126 && @issue.parent
abd5 = (@issue.parent&.parent&.custom_field_value(293) || 0).to_f if tracker_id == 126 && @issue.parent
abd6 = (@issue.parent&.custom_field_value(293) || 0).to_f if @issue.parent
abd200 = (@issue.parent&.custom_field_value(294) || 0).to_f if @issue.parent
abd211 = (@issue.parent&.custom_field_value(292) || 0).to_f if @issue.parent
# Change the tracker_id number to your bill tracker_id:
if tracker_id==128 && status_id==33 && @issue

@company_issue = @issue.parent if @issue.parent
@tender_issue = @company_issue.parent if @company_issue.parent
@budget_issue = @tender_issue.parent if @tender_issue.parent
end
if parent.present? && self.parent.redmine_my_rules_no_open_descendants? && tracker_id == 128 && status_id == 33 && @issue.parent&.custom_field_value(293).present?
abd1 = @issue.parent&.custom_field_value(293).to_f
if abd1 == 0 
         @issue.parent.update({:status_id=>28})
end
abd2 = @issue.parent.parent.custom_field_value(293).to_f
if abd2 == 0 && self.parent.parent.redmine_my_rules_no_open_descendants? 
         @issue.parent.parent.update({:status_id=>8})
end
abd3 = @issue.root.custom_field_value(293).to_f
if abd3 == 0 && self.root.redmine_my_rules_no_open_descendants? 
         @issue.root.update({:status_id=>21})
end
end
if  parent.present?  && tracker_id == 128 && status_id == 33 && @issue.parent&.custom_field_value(293).present?
if abd1!=0 
    @issue.parent.update({:status_id=>71})
end
if abd2!=0
@issue.parent.parent.update({:status_id=>7})
end
if abd3!=0
@issue.root.update({:status_id=>20})
end
end

if parent.present? && self.parent.redmine_my_rules_no_open_descendants? && tracker_id == 126 && status_id == 28 && @issue.parent&.custom_field_value(293).present?
abd4 = @issue.parent&.custom_field_value(293).to_f
if abd4 == 0 
         @issue.parent.update({:status_id=>8})
end
abd5 = @issue.parent&.parent&.custom_field_value(293).to_f
if abd5 == 0 && self.root.redmine_my_rules_no_open_descendants? 
         @issue.root.update({:status_id=>21})
end
end
if  parent.present?  && tracker_id == 126 && status_id == 28 && @issue.parent&.custom_field_value(293).present?
if abd4!=0
@issue.parent.update({:status_id=>7})
end
if abd5!=0
@issue.root.update({:status_id=>20})
end
end

if !self.parent.nil? &&  self.root.redmine_my_rules_no_open_descendants? && status_id == 8 && @issue.parent&.custom_field_value(293).present?
abd6 = @issue.parent&.custom_field_value(293).to_f
abd200 = @issue.parent&.custom_field_value(294).to_f
abd211 = @issue.parent&.custom_field_value(292).to_f
if abd6 == 0 
         @issue.parent.update({:status_id=>21})

end
end
if !self.parent.nil?  && status_id == 8 && @issue.parent&.custom_field_value(293).present? && abd6!=0 && abd200 != abd211 && abd211 >1
     @issue.parent.update({:status_id=>20})
end

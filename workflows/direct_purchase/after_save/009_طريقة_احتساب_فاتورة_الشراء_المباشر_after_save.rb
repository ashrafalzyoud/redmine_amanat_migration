# Change the tracker_id number to your bill tracker_id:
abd40 = nil
abd41 = nil
abd42 = nil
if tracker_id==162  && @issue && status_id==33

@company_issue = @issue.parent if @issue.parent
end
if  !self.parent.nil? &&  self.root.redmine_my_rules_no_open_descendants? && tracker_id == 162 && status_id == 33 && @issue.parent&.custom_field_value(293).present?
abd40= RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(293)) 
abd41 = RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(294))
abd42 = RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(292))

if abd40 == 0 && abd41==abd42
        @issue.parent.update({:status_id=>8})
end
end
if tracker_id == 162 && status_id == 33 && @issue.parent && abd40&.nonzero?
        @issue.parent.update({:status_id=>7})

end

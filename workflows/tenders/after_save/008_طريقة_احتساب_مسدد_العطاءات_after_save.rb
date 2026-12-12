abd1 = RedmineMyRules::Services::FinancialMath.money((@issue.parent&.custom_field_value(293) || 0)) if tracker_id == 128 && @issue.parent
abd2 = RedmineMyRules::Services::FinancialMath.money((@issue.parent&.parent&.custom_field_value(293) || 0)) if tracker_id == 128 && @issue.parent
abd3 = RedmineMyRules::Services::FinancialMath.money((@issue.root&.custom_field_value(293) || 0)) if tracker_id == 128
abd4 = RedmineMyRules::Services::FinancialMath.money((@issue.parent&.custom_field_value(293) || 0)) if tracker_id == 126 && @issue.parent
abd5 = RedmineMyRules::Services::FinancialMath.money((@issue.parent&.parent&.custom_field_value(293) || 0)) if tracker_id == 126 && @issue.parent
abd6 = RedmineMyRules::Services::FinancialMath.money((@issue.parent&.custom_field_value(293) || 0)) if @issue.parent
abd200 = RedmineMyRules::Services::FinancialMath.money((@issue.parent&.custom_field_value(294) || 0)) if @issue.parent
abd211 = RedmineMyRules::Services::FinancialMath.money((@issue.parent&.custom_field_value(292) || 0)) if @issue.parent
# Change the tracker_id number to your bill tracker_id:
if tracker_id==128 && status_id==33 && @issue

@company_issue = @issue.parent if @issue.parent
@tender_issue = @company_issue.parent if @company_issue.parent
@budget_issue = @tender_issue.parent if @tender_issue.parent
end
if parent.present? && self.parent.redmine_my_rules_no_open_descendants? && tracker_id == 128 && status_id == 33 && @issue.parent&.custom_field_value(293).present?
abd1 = RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(293))
if abd1 == 0 
         @issue.parent.update({:status_id=>28})
end
abd2 = RedmineMyRules::Services::FinancialMath.money(@issue.parent.parent.custom_field_value(293))
if abd2 == 0 && self.parent.parent.redmine_my_rules_no_open_descendants? 
         @issue.parent.parent.update({:status_id=>8})
end
abd3 = RedmineMyRules::Services::FinancialMath.money(@issue.root.custom_field_value(293))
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
abd4 = RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(293))
if abd4 == 0 
         @issue.parent.update({:status_id=>8})
end
abd5 = RedmineMyRules::Services::FinancialMath.money(@issue.parent&.parent&.custom_field_value(293))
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
abd6 = RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(293))
abd200 = RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(294))
abd211 = RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(292))
if abd6 == 0 
         @issue.parent.update({:status_id=>21})

end
end
if !self.parent.nil?  && status_id == 8 && @issue.parent&.custom_field_value(293).present? && abd6!=0 && abd200 != abd211 && abd211 >1
     @issue.parent.update({:status_id=>20})
end

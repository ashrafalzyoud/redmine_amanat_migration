abd30 = nil
abd31 = nil
abd32 = nil
abd30 = RedmineMyRules::Services::FinancialMath.money((@issue.parent&.custom_field_value(293) || 0)) if tracker_id == 161 && @issue.parent
abd31 = RedmineMyRules::Services::FinancialMath.money((@issue.parent&.parent&.custom_field_value(293) || 0)) if tracker_id == 161 && @issue.parent
abd32 = RedmineMyRules::Services::FinancialMath.money((@issue.parent&.custom_field_value(293) || 0)) if tracker_id == 159 && @issue.parent
# Change the tracker_id number to your bill tracker_id:
if tracker_id==161 && @issue && status_id==33

@tender_issue = @issue.parent if @issue.parent
@budget_issue = @tender_issue.parent if @tender_issue.parent

end
if parent.present? && self.parent.redmine_my_rules_no_open_descendants? && tracker_id == 161 && status_id == 33 && @issue.parent&.custom_field_value(293).present?
abd30 = RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(293))
if abd30 == 0 && self.parent.redmine_my_rules_no_open_descendants?
         @issue.parent.update({:status_id=>72})

    end
abd31 = RedmineMyRules::Services::FinancialMath.money(@issue.parent&.parent&.custom_field_value(293))
if abd31 == 0 && self.root.redmine_my_rules_no_open_descendants? && @issue.root.custom_field_value(293).present?
         @issue.root.update({:status_id=>8})

    end
end
if parent.present?  && tracker_id == 161 && status_id == 33 && @issue.parent&.custom_field_value(293).present?
if abd30&.nonzero?
     @issue.parent.update({:status_id=>27})
    end
if abd31&.nonzero? && @issue.root.custom_field_value(293).present?
     @issue.root.update({:status_id=>7})
    end
end


if !self.parent.nil? && self.root.redmine_my_rules_no_open_descendants? && tracker_id == 159 && status_id == 72 &&  @issue.parent&.custom_field_value(293).present?
abd32 = RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(293))
if abd32 == 0  && self.root.redmine_my_rules_no_open_descendants?
        @issue.parent.update({:status_id=>8})   
    end
end
if !self.parent.nil? && tracker_id == 159 && status_id == 72 &&  @issue.parent&.custom_field_value(293).present?
if abd32&.nonzero?
        @issue.parent.update({:status_id=>7})   
    end
end

submitted_field = RedmineMyRules::Configuration.tender_field_id(:submitted)
paid_field = RedmineMyRules::Configuration.tender_field_id(:paid)
unpaid_field = RedmineMyRules::Configuration.tender_field_id(:unpaid)
if self.tracker_id == RedmineMyRules::Configuration.tender_tracker_id(:payment) && status_id == 30
if new_record?
@O=  RedmineMyRules::Services::FinancialMath.money(@issue.custom_field_value(submitted_field)) 
else
@O= RedmineMyRules::Services::FinancialMath.money((RedmineMyRules::Services::FinancialMath.money(@issue.custom_field_value(submitted_field)) - RedmineMyRules::Services::FinancialMath.money(custom_value_for(submitted_field).try(&:value_was))))
end
if @issue.parent&.custom_field_value(unpaid_field).present?
@P= RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(unpaid_field)) 
else
@P= RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(RedmineMyRules::Configuration.tender_field_id(:referral)))
end
if (@O>@P)
@S= (@O-@P).round(3)
errors.add(:base," القيمة المدخلة #{RedmineMyRules::Services::FinancialMath.text(@O)}")
errors.add(:base," القيمة المتبقية  والمسموحة للفاتورة #{RedmineMyRules::Services::FinancialMath.text(@P)}")
errors.add(:base,"  لا يمكن اضافة فيمة الدفعة لان قيمة التجاوز #{RedmineMyRules::Services::FinancialMath.text(@S)}")
end
end
if self.tracker_id == RedmineMyRules::Configuration.tender_tracker_id(:payment) && status_id == 33
if new_record?
@O=  RedmineMyRules::Services::FinancialMath.money(@issue.custom_field_value(paid_field)) 
else
@O= RedmineMyRules::Services::FinancialMath.money((RedmineMyRules::Services::FinancialMath.money(@issue.custom_field_value(paid_field)) - RedmineMyRules::Services::FinancialMath.money(custom_value_for(paid_field).try(&:value_was))))
end
if @issue.parent&.custom_field_value(unpaid_field).present?
@P= RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(unpaid_field)) 
else
@P= RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(RedmineMyRules::Configuration.tender_field_id(:referral))) 
end
if (@O>@P)
@S= (@O-@P).round(3)
errors.add(:base," القيمة المدخلة #{RedmineMyRules::Services::FinancialMath.text(@O)}")
errors.add(:base," القيمة المتبقية  والمسموحة للفاتورة #{RedmineMyRules::Services::FinancialMath.text(@P)}")
errors.add(:base,"  لا يمكن اضافة فيمة الدفعة لان قيمة التجاوز #{RedmineMyRules::Services::FinancialMath.text(@S)}")
end
end

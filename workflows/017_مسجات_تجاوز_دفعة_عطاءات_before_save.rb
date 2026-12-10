submitted_field = RedmineMyRules::Configuration.tender_field_id(:submitted)
paid_field = RedmineMyRules::Configuration.tender_field_id(:paid)
unpaid_field = RedmineMyRules::Configuration.tender_field_id(:unpaid)
if self.tracker_id == RedmineMyRules::Configuration.tender_tracker_id(:payment) && status_id == 30
if new_record?
@O=  @issue.custom_field_value(submitted_field).to_f.round(3) 
else
@O= (@issue.custom_field_value(submitted_field).to_f - custom_value_for(submitted_field).try(&:value_was).to_f).to_f.round(3)
end
if @issue.parent&.custom_field_value(unpaid_field).present?
@P= @issue.parent&.custom_field_value(unpaid_field).to_f.round(3) 
else
@P= @issue.parent&.custom_field_value(RedmineMyRules::Configuration.tender_field_id(:referral)).to_f.round(3)
end
if (@O>@P)
@S= (@O-@P).round(3)
errors.add(:base," القيمة المدخلة #{@O.to_f}")
errors.add(:base," القيمة المتبقية  والمسموحة للفاتورة #{@P.to_f.round(3)}")
errors.add(:base,"  لا يمكن اضافة فيمة الدفعة لان قيمة التجاوز #{@S.to_f.round(3)}")
end
end
if self.tracker_id == RedmineMyRules::Configuration.tender_tracker_id(:payment) && status_id == 33
if new_record?
@O=  @issue.custom_field_value(paid_field).to_f.round(3) 
else
@O= (@issue.custom_field_value(paid_field).to_f - custom_value_for(paid_field).try(&:value_was).to_f).to_f.round(3)
end
if @issue.parent&.custom_field_value(unpaid_field).present?
@P= @issue.parent&.custom_field_value(unpaid_field).to_f.round(3) 
else
@P= @issue.parent&.custom_field_value(RedmineMyRules::Configuration.tender_field_id(:referral)).to_f.round(3) 
end
if (@O>@P)
@S= (@O-@P).round(3)
errors.add(:base," القيمة المدخلة #{@O.to_f}")
errors.add(:base," القيمة المتبقية  والمسموحة للفاتورة #{@P.to_f}")
errors.add(:base,"  لا يمكن اضافة فيمة الدفعة لان قيمة التجاوز #{@S.to_f}")
end
end

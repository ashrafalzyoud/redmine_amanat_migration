observed_field = RedmineMyRules::Configuration.tender_field_id(:observed)
referral_field = RedmineMyRules::Configuration.tender_field_id(:referral)
paid_field = RedmineMyRules::Configuration.tender_field_id(:paid)
unpaid_field = RedmineMyRules::Configuration.tender_field_id(:unpaid)
savings_field = RedmineMyRules::Configuration.tender_field_id(:savings)
if @issue.custom_field_value(observed_field).present? && !@issue.custom_field_value(referral_field).present?  && (@issue.custom_field_value(paid_field).to_f == 0  ||  !@issue.custom_field_value(paid_field).present?)
self.custom_field_values = { unpaid_field => @issue.custom_field_value(observed_field).to_f }
self.custom_field_values = { savings_field => '' }
self.custom_field_values = { paid_field => '0' }
end
if @issue.custom_field_value(observed_field).present?  &&  @issue.custom_field_value(referral_field).present?&& (@issue.custom_field_value(paid_field).to_f == 0  ||  !@issue.custom_field_value(paid_field).present?)
self.custom_field_values = { unpaid_field => @issue.custom_field_value(referral_field).to_f }
self.custom_field_values = { paid_field => '0' }
end
if tracker_id == RedmineMyRules::Configuration.tender_tracker_id(:company)  &&  @issue.custom_field_value(referral_field).present? && (@issue.custom_field_value(paid_field).to_f == 0  ||  !@issue.custom_field_value(paid_field).present?)
self.custom_field_values = { unpaid_field => @issue.custom_field_value(referral_field).to_f }
self.custom_field_values = { paid_field => '0' }
end

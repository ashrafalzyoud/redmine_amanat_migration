if [121,122,123,124, 232, 233, 234, 235].include?(tracker_id)
observed_field = RedmineMyRules::Configuration.tender_field_id(:observed)
self.custom_field_values = { observed_field => RedmineMyRules::Services::FinancialMath.text(RedmineMyRules::Services::CustomValueSum.call(scope: self.children, field_id: observed_field))} 
end

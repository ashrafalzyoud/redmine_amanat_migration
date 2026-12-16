# The rollup (FinancialRollups) has already written paid/referral/unpaid/savings on the company.
# When a direct-purchase invoice becomes paid, the company is fully paid (8) once nothing is left
# unpaid, otherwise it stays in progress (7).
invoice_tracker = RedmineMyRules::Configuration.id(:trackers, :direct_purchase)
paid_status = RedmineMyRules::Configuration.id(:statuses, :paid)

if tracker_id == invoice_tracker && status_id == paid_status && parent_id
  company = Issue.find_by(id: parent_id)
  unpaid_field = RedmineMyRules::Configuration.id(:fields, :unpaid_amount)
  stored_unpaid = company && CustomValue.where(customized_type: 'Issue', customized_id: company.id,
                                               custom_field_id: unpaid_field).pick(:value)
  unless stored_unpaid.nil?
    unpaid = RedmineMyRules::Services::FinancialMath.money(stored_unpaid)
    new_status = RedmineMyRules::Configuration.id(:statuses, unpaid <= 0 ? :item_fully_paid : :item_partially_paid)
    if company.status_id != new_status && !company.update(status_id: new_status)
      Rails.logger.warn("[redmine_my_rules] company ##{company.id} status not changed: #{company.errors.full_messages.join(', ')}")
    end
  end
end

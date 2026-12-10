if custom_field_value(372).present?
  company_id = custom_field_value(372).to_i
  company = Contact.find_by(id: company_id)
  if company
    contact_fields = [60, 61, 543, 544, 545]
    copied_values = contact_fields.each_with_index.to_h do |field_id, index|
      target_id = 549 + index
      [target_id, CustomValue.where(customized_type: 'Contact', customized_id: company_id,
                                    custom_field_id: field_id).pick(:value).to_s]
    end
    self.custom_field_values = copied_values.merge(554 => company_id, 548 => company.phone.to_s)
  else
    errors.add(:base, 'الشركة المحددة غير موجودة في جهات الاتصال.')
  end
end

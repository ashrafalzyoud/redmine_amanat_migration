if self.is_a?(Invoice)
  # Validate `contact_id`
  if contact_id.blank?
     errors.add(:base, "يرجى ادخال الشركة")
  end

  # Validate custom fields
  custom_text = custom_field_value(629)
  date_field = custom_field_value(630)
  
  if custom_text.blank? || date_field.blank?
    errors.add(:base, "يرجى ادخال    رقم الفاتورة وتاريخ الفاتورة.")
  end

  year = Date.parse(date_field.to_s).year rescue nil
  if year.blank?
    errors.add(:base, "تاريخ الفاتورة غير صالح")
  end

  # Check duplicates
  text_duplicates = Invoice.joins(:custom_values)
                           .where(contact_id: contact_id)
                           .where("custom_values.custom_field_id = 629 AND custom_values.value = ?", custom_text)
                           .where("custom_values.customized_type = 'Invoice'")
                           .where.not(id: id)

  year_duplicates = Invoice.joins(:custom_values)
                            .where(contact_id: contact_id)
                            .where(custom_values: { custom_field_id: 630, customized_type: 'Invoice' })
                            .where.not(id: id)
                            .to_a
                            .select do |invoice|
                              begin
                                Date.parse(invoice.custom_field_value(630).to_s).year == year
                              rescue ArgumentError, TypeError
                                false
                              end
                            end

  duplicates = text_duplicates.pluck(:id) & year_duplicates.map(&:id)

  if duplicates.any?
    errors.add(:base, "يوجد فاتورة مكررة لنفس الشركة #{custom_text} ولنفس رقم الفاتورة.")
  end

  # Validate related issues
  related_issue_ids = custom_field_value(663).to_s.split(',').map(&:to_i)
  if related_issue_ids.blank?
    errors.add(:base, "يرجى ادخال رقم بند عمل الدفعة.")
  else
    valid_related_issues = Issue.where(id: related_issue_ids, project_id: project_id, tracker_id: [128, 161, 162])
    invalid_ids = related_issue_ids - valid_related_issues.pluck(:id)

    if invalid_ids.any?
      errors.add(:base, "المسائل ذات المعرفات التالية غير صالحة لأنها ليست في نفس المشروع أو لا تنتمي إلى أنواع التعقب المسموح بها: #{invalid_ids.join(', ')}.")
    end
  end
end

self.visibility=1
if !new_record? && will_save_change_to_first_name?
  errors.add(:name, "لا يمكن تعديل اسم الشركة")
end

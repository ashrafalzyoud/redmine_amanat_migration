## التأكدانه المستودع مرتبط بأب من نوع شركة توريد
if @issue.parent&.tracker_id.blank? && @issue.tracker_id == 231 
  errors.add(:base,"يجب ربط المستودع ببند عمل من نوع: شركة توريد")
  errors.add(:base," يتم اضافة الرقم الخاص ببند العمل الأصلي في حقل: بند العمل الأصلي - parent ID")
end
if  @issue.parent&.tracker_id !=230 && @issue.tracker_id == 231
  errors.add(:base,"يجب ربط المستودع ببند عمل من نوع: شركة توريد")
end  
## التأكد انه شركة التوريد مرتبطة ببند من نوع عطاء
if  [121, 122, 123, 232, 233, 124, 234, 235].exclude?(@issue.parent&.tracker_id) && @issue.tracker_id == 230
  errors.add(:base," يجب ربط شركة التوريد ببند عمل من نوع عطاء ")
end
if @issue.parent&.tracker_id.blank? && @issue.tracker_id == 230
  errors.add(:base,"يجب ربط شركة توريد ببند عمل من نوع عطاء")
  errors.add(:base," يتم اضافة الرقم الخاص ببند العمل الأصلي في حقل: بند العمل الأصلي - parent ID")
end

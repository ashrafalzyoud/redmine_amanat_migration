if [224].include?(@issue.parent&.tracker_id) && @issue.tracker_id != 225
  errors.add(:base,"  يجب اضافة بند اجتماع تحت بند الشكوى")
else if @issue.parent&.tracker_id.blank? && [225].include?(@issue.tracker_id)
 errors.add(:base," لا يمكن أن يكون بند العمل الرئيسي إلا الشكوى")
end
end

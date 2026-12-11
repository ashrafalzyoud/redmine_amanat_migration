if [161,162,128].include?(@issue.parent&.tracker_id) && @issue.tracker_id != 99999
  errors.add(:base,"  لا يمكن اضافة بنود عمل تحت الدفعة")
else if @issue.parent&.tracker_id.blank? && [126,128,161,162,159,160].include?(@issue.tracker_id)
 errors.add(:base," لا يمكن أن يكون بند العمل الرئيسي إلا بند تسديد")
end
end

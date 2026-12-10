if  [241,239,85,3,72,32,57,170,171,111,33,8,34,9,65,66,14,133,10,132,131,12,13,86,87,130,102,61,28,62,63,41,29,68,30,31,1,4,71,67,64,42,43,44,45,46,47,48,49,5,104,50,105,6,106,51,52,53,7,107,108,75,109,110,134,54,55,2,77,84,78,79,80,81,82,83,96,97,98,99,100,101,135,35,36,37,38,39,40,95,58,59,60,16,17,18,19,20,21,22,23,24,25,26,27,13,6,137,76,88,89,90,91,92,93,94,138,69,70,73,74,112,139,242].include?(self.tracker_id) ## بند التسديد
if @issue.custom_field_value(27).present?
@issue.start_date=@issue.custom_field_value(27) ##تاريخ ورود طلب الشراء
@tsd= self.custom_field_value(27).to_date
@issue.due_date=@tsd+180
end
end
if [121,122,123,124, 232, 233, 234, 235].include?self.tracker_id ## عطاء
if @issue.custom_field_value(34).present?
@atta= @issue.custom_field_value(34).to_date
@issue.start_date= @issue.custom_field_value(34) ##تاريخ تحويل المعاملة الى  لجان
@issue.due_date=@atta+70  
end
end
if self.tracker_id == 126 ## شركة عطاءات
if @issue.custom_field_value(28).present?
@issue.start_date= @issue.custom_field_value(28)  ##تاريخ تبليغ الشركة بالإحالة
end
if @issue.custom_field_value(398).present?
@issue.due_date= @issue.custom_field_value(398) ## أخر موعد للتوريد
end
end
if self.tracker_id == 128 ## دفعة عطاءات
if @issue.custom_field_value(396).present?
@payment = @issue.custom_field_value(396).to_date ## تاريخ كتاب التسديد
@issue.due_date=@payment+14
end
end

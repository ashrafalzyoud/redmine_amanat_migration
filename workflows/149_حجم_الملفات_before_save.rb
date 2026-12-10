big_group_id = 70
normal_limit = 3048000
current_user = User.current
file_size = self.filesize.to_i
if User.current 
	if !User.current.groups.map(&:id).include? (big_group_id) 
		if file_size > normal_limit
			errors.add(:base, "لقد تجاوزت الحد المسموح به لحجم الملف! يرجى اعادة رفع الملف بحجم اصغر من 3 ميجابايت")
		end
	end
end

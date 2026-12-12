if [241,239,1, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 26, 27, 28, 29, 30, 31, 33, 40, 41, 42, 43, 52, 53, 54, 55, 56, 58, 66, 67, 68, 71, 72, 78, 79, 80, 81, 82, 83, 84, 85, 86, 87, 88, 89, 90,242].include?(status_id)   
assignee_from_field = project&.custom_field_value(602).to_s.strip
if assignee_from_field.match?(/\A\d+\z/) && assignee_from_field.to_i.positive?
   self.assigned_to_id = assignee_from_field.to_i
elsif ![21, 28, 27, 149, 18, 25, 20, 24, 14, 26, 281, 48, 282, 31].include?(self.assigned_to_id)
   errors.add(:base," يرجى اختيار الادارة المعنية كمحال إليه ")
   return true
end
end
if status_id == 2
@issue.assigned_to_id = 56
end
if status_id == 32 
@issue.assigned_to_id = 61
end
if status_id == 44 
@issue.assigned_to_id = 62
end
if status_id == 36 
@issue.assigned_to_id = 63
end
if status_id == 45 
@issue.assigned_to_id = 72
end
if status_id == 46 
@issue.assigned_to_id = 65
end
if status_id == 47 
@issue.assigned_to_id = 64
end
if status_id == 37 
@issue.assigned_to_id = 66
end
if status_id == 38 
@issue.assigned_to_id = 67
end
if status_id == 39
@issue.assigned_to_id = 68
end
if status_id == 69
@issue.assigned_to_id = 241
end

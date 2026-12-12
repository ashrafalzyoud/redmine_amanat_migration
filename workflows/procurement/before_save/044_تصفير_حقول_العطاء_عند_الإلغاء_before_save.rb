# frozen_string_literal: true

if status_id == 22 && will_save_change_to_status_id? &&
   [121, 122, 123, 124, 232, 233, 234, 235].include?(tracker_id)
  self.custom_field_values = { 68 => 0, 239 => 0, 292 => 0, 293 => 0, 294 => 0, 295 => 0 }
end

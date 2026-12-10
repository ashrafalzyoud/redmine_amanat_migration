# frozen_string_literal: true
# Read-only status of Redmine's numbering field definitions.
require 'json'
puts 'Amanat numbering fields (READ ONLY):'
RedmineAmanatMigration::FieldIds.numbers.each do |field_id|
  field = IssueCustomField.find_by(id: field_id)
  if field.nil?
    puts "  ##{field_id}: NOT FOUND"
    next
  end
  pairs = RedmineAmanatMigration::NumberingForm.choices(field)
  puts "  ##{field_id}: #{field.name.inspect} format=#{field.field_format.inspect} " \
       "multiple=#{field.multiple?} allowed_options=#{pairs.length}"
  if field_id == 418
    puts RedmineAmanatMigration::NumberingForm.text_compatible?(field) ?
      '    commitment: free text control supported' :
      '    commitment: list format cannot accept unrestricted free text without changing the Redmine custom field definition'
  else
    puts "    first options: #{pairs.first(5).inspect}"
  end
end
puts 'No database records or plugin settings were modified.'

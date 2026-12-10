# Read-only. Run using Rails runner as the Redmine service account.
require 'json'
require 'etc'
id = Integer(ENV.fetch('ATTACHMENT_ID', '355369'))
a = Attachment.find_by(id: id)
abort "Attachment ##{id} not found in database" unless a
path = a.diskfile
owner = a.container
result = {
  attachment_id: a.id, filename: a.filename,
  container_type: a.container_type, container_id: a.container_id,
  issue_id: (a.container_type == 'Issue' ? a.container_id : (owner.respond_to?(:customized_type) && owner.customized_type == 'Issue' ? owner.customized_id : nil)),
  custom_field_id: (owner.respond_to?(:custom_field_id) ? owner.custom_field_id : nil),
  field_value: (owner.respond_to?(:custom_field_id) ? owner.value : nil),
  attachment_storage: Attachment.storage_path.to_s,
  disk_directory: (a.respond_to?(:disk_directory) ? a.disk_directory : nil),
  disk_filename: a.disk_filename, expected_path: path,
  process_user: Etc.getpwuid(Process.euid).name,
  file_exists: path && File.file?(path),
  file_readable: path && File.readable?(path),
  parent_directory_exists: path && File.directory?(File.dirname(path)),
  parent_directory_searchable: path && File.executable?(File.dirname(path)),
  parent_directory_writable: path && File.writable?(File.dirname(path))
}
puts JSON.pretty_generate(result)

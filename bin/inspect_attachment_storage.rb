# frozen_string_literal: true

# Usage from the Redmine root:
# RAILS_ENV=production bundle exec rails runner plugins/redmine_amanat_migration/bin/inspect_attachment_storage.rb
# Read-only. Run during a quiet period so in-progress copies are not reported.
require 'find'

root = File.expand_path(Attachment.storage_path)
abort 'مجلد المرفقات غير متاح' unless File.directory?(root)

plugin_name = /\A\d{12}_amanat_[a-f0-9]{24}_.+\z/
old_quarantine = /\.amanat_undo_\d+_[a-f0-9]{16}\z/
cutoff = Time.now - 24 * 60 * 60
findings = 0

Find.find(root) do |path|
  next unless File.file?(path) && !File.symlink?(path) && File.mtime(path) < cutoff

  name = File.basename(path)
  original = name.sub(old_quarantine, '')
  next unless original.match?(plugin_name)

  directory = File.dirname(path).delete_prefix(root).delete_prefix('/')
  attachment = Attachment.find_by(disk_directory: directory, disk_filename: original)
  if original != name && attachment && !File.exist?(File.join(File.dirname(path), original))
    puts "QUARANTINED_REFERENCED ##{attachment.id} #{path.inspect}"
  elsif !attachment || original != name
    puts "UNREFERENCED #{path.inspect}"
  else
    next
  end
  findings += 1
end

puts "Review candidates: #{findings}"

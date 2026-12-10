# frozen_string_literal: true
require 'minitest/autorun'
class SubjectPreservationTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  def test_new_subject_is_taken_from_source_issue
    profile = File.read(File.join(ROOT,'lib/redmine_amanat_migration/item_transformation.rb'), encoding:'UTF-8')
    engine = File.read(File.join(ROOT,'lib/redmine_amanat_migration/engine.rb'), encoding:'UTF-8')
    assert_includes profile, 'subject = issue.subject.to_s'
    refute_includes profile, "subject = 'أمانات'"
    assert_includes engine, "attrs['subject'] = amanat_item.fetch(:subject)"
    assert_includes engine, 'cloned_item.subject == @source.subject'
  end
  def test_old_setting_does_not_control_subject
    init = File.read(File.join(ROOT, 'init.rb'), encoding:'UTF-8')
    ui = File.read(File.join(ROOT, 'app/views/settings/_redmine_amanat_migration.html.erb'),encoding:'UTF-8')
    refute_includes init, "'amanat_new_subject' =>"
    refute_includes ui, 'settings[amanat_new_subject]'
  end
end


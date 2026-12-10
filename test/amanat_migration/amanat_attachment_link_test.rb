# frozen_string_literal: true
require 'minitest/autorun'
require 'tmpdir'
require 'digest'
require_relative '../../lib/redmine_amanat_migration/configuration'
require_relative '../../lib/redmine_amanat_migration/engine'

class AttachmentLinkTest < Minitest::Test
  def engine = RedmineAmanatMigration::Engine.allocate

  def test_copy_is_a_hard_link_and_survives_deleting_the_original
    Dir.mktmpdir do |dir|
      src = File.join(dir, 'a.bin')
      dst = File.join(dir, 'b.bin')
      File.binwrite(src, 'x' * 1_000_000)
      engine.send(:copy_attachment_file!, src, dst, 1)
      assert_equal File.stat(src).ino, File.stat(dst).ino
      File.delete(src)
      assert_equal 1_000_000, File.size(dst)
    end
  end

  def test_falls_back_to_verified_copy_when_linking_is_refused
    Dir.mktmpdir do |dir|
      src = File.join(dir, 'a.bin')
      dst = File.join(dir, 'b.bin')
      File.binwrite(src, 'hello')
      File.singleton_class.send(:alias_method, :__orig_link, :link)
      File.define_singleton_method(:link) { |*_| raise Errno::EPERM }
      begin
        engine.send(:copy_attachment_file!, src, dst, 1)
      ensure
        File.singleton_class.send(:alias_method, :link, :__orig_link)
      end
      refute_equal File.stat(src).ino, File.stat(dst).ino
      assert_equal 'hello', File.binread(dst)
    end
  end
end


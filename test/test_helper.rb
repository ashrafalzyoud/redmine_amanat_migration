# frozen_string_literal: true

# Standalone test helper: runs WITHOUT a Redmine installation (only minitest).
# It stubs the few Rails/Redmine APIs the plugin touches. DB-backed behaviour
# (SQL sums, callbacks on real Issue records) must still be checked in Redmine.
Encoding.default_external = Encoding::UTF_8
Encoding.default_internal = Encoding::UTF_8
require 'minitest/autorun'
require 'logger'
require 'stringio'
require 'yaml'

class Object
  def blank?; respond_to?(:empty?) ? empty? : !self; end
  def present?; !blank?; end
  def presence; present? ? self : nil; end
  def deep_dup; Marshal.load(Marshal.dump(self)); end
end

module Rails
  LOG = StringIO.new
  def self.logger; @logger ||= Logger.new(LOG); end
  def self.configuration; @configuration ||= Struct.new(:x) { def to_prepare(&_b); end }.new; end

  def self.application
    @application ||= Struct.new(:config).new(
      Struct.new(:hooks) { def after_initialize(&b); (hooks << b); end }.new([])
    )
  end
end

# Mimics Redmine's Setting: one cached object per name until it is written.
class Setting
  @available = {}
  @rows = {}
  @cache = {}
  class << self
    attr_accessor :table_available

    def reset!; @available = {}; @rows = {}; @cache = {}; @table_available = true; end
    def available_settings; @available; end

    def define_setting(name, options = {})
      @available[name.to_s] = options
      define_singleton_method(name) { self[name] }
      define_singleton_method("#{name}=") { |value| self[name] = value }
    end

    def [](name)
      @cache[name.to_s] ||= (@rows.key?(name.to_s) ? Marshal.load(@rows[name.to_s]) : @available.fetch(name.to_s)['default'].deep_dup)
    end

    def []=(name, value)
      @rows[name.to_s] = Marshal.dump(value)
      @cache.delete(name.to_s)
    end

    def table_exists?; raise 'no database' unless @table_available; true; end
  end
end

PLUGIN_ROOT = File.expand_path('..', __dir__)
$LOAD_PATH.unshift File.join(PLUGIN_ROOT, 'lib')

def reset_settings!
  Setting.reset!
  Setting.define_setting('plugin_redmine_amanat_migration', 'default' => {}, 'serialized' => true)
  Setting.define_setting('plugin_redmine_my_rules', 'default' => {}, 'serialized' => true)
end
reset_settings!

require 'redmine_my_rules'

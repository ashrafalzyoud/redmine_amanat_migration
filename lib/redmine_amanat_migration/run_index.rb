# frozen_string_literal: true
require 'set'
require 'json'
require_relative 'field_ids'

module RedmineAmanatMigration
  # Answers "was this issue created by a recorded Amanat migration?" without
  # touching the database for ordinary issues. The plugin's validation and
  # controller patches run for EVERY issue in Redmine, so this must be free
  # for the 99.9% of issues that have nothing to do with the plugin.
  #
  # The set of migrated ids is tiny (one row per migration) and cached per
  # process for TTL seconds. An issue created within RECENT seconds that is
  # not yet in the cache is checked against the database, so a freshly
  # migrated item is recognised immediately by any worker process.
  module RunIndex
    TABLE = 'amanat_migration_runs'
    TTL = 60
    RECENT = 900

    module_function

    def connection = Issue.connection

    def invalidate!
      @cache = nil
    end

    def ids
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      cache = @cache
      return cache.last if cache && now - cache.first <= TTL
      db = connection
      ids = if db.data_source_exists?(TABLE)
              db.select_values("SELECT new_issue_id FROM #{db.quote_table_name(TABLE)}").map(&:to_i).to_set
            else
              Set.new
            end
      @cache = [now, ids].freeze
      ids
    end

    def recent?(issue)
      created = issue.respond_to?(:created_on) ? issue.created_on : nil
      created.nil? || (Time.now - created) < RECENT
    end

    # Cheap guard used by validation, save patch and form hook.
    def migrated?(issue)
      return false unless issue && issue.persisted?
      return true if ids.include?(issue.id)
      return false unless recent?(issue)
      db = connection
      return false unless db.data_source_exists?(TABLE)
      !!db.select_value("SELECT 1 FROM #{db.quote_table_name(TABLE)} WHERE new_issue_id=#{db.quote(issue.id)} LIMIT 1")
    end

    def numbering_fields(issue_id, report_json: nil)
      if report_json.nil?
        db = connection
        report_json = db.select_value("SELECT report_json FROM #{db.quote_table_name(TABLE)} WHERE new_issue_id=#{db.quote(issue_id)} LIMIT 1")
      end
      ids = report_json.is_a?(String) && JSON.parse(report_json).fetch('numbering_field_ids', nil)
      ids.is_a?(Array) && ids.length == 3 ? ids.map(&:to_i) : FieldIds.numbers
    end

    def scenario(issue_id)
      db = connection
      row = db.select_one("SELECT scenario FROM #{db.quote_table_name(TABLE)} WHERE new_issue_id=#{db.quote(issue_id)} LIMIT 1")
      row && row['scenario'].to_s
    end
  end
end

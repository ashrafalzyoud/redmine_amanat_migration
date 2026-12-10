# frozen_string_literal: true

module RedmineAmanatMigration
  module SaveFeedback
    module_function

    # Some Custom Workflows versions halt an after-save callback with :abort.
    # Catch it only for operations owned by the migration.
    def allow_save
      catch(:abort) { return yield }
      false
    end

    def messages(record)
      record.errors.full_messages.map(&:to_s).reject(&:blank?).uniq
    end

    def report_unexpected(error, operation:, reference:)
      return unless defined?(Rails) && Rails.logger

      Rails.logger.error("[amanat_migration] #{operation} ref=#{reference} #{error.class}: " \
                         "#{Array(error.backtrace).first(8).join(' | ')}")
    end
  end
end

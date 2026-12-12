# frozen_string_literal: true

module RedmineMyRules
  module Services
    # Safe deadlock handling for a whole save request.
    #
    # MySQL rolls back the entire transaction when it picks a deadlock victim, so
    # nothing may continue inside that transaction and a retry is only correct at
    # the outermost level, after the rollback. Therefore:
    #   * deadlock errors are re-raised by inner code (never swallowed), and
    #   * the retry wraps the controller action, never a nested transaction.
    # Opt-in through the `deadlock_retry` setting; limited to MAX_RETRIES.
    module DeadlockRetry
      MAX_RETRIES = 2

      module_function

      def deadlock?(error)
        return true if defined?(::ActiveRecord::Deadlocked) && error.is_a?(::ActiveRecord::Deadlocked)
        return true if defined?(::ActiveRecord::LockWaitTimeout) && error.is_a?(::ActiveRecord::LockWaitTimeout)

        false
      end

      def enabled?
        Configuration.setting('deadlock_retry').to_s == '1'
      end

      def transaction_open?
        ::Issue.connection.transaction_open?
      end

      def delay(attempt)
        (0.05 * attempt) + (rand * 0.05)
      end

      # before_retry runs after the back-off and before the next attempt. The
      # caller uses it to rebuild state the failed attempt may have changed (the
      # in-memory Issue keeps its dirty/value_was state after a rollback, which
      # would make the next attempt compute a zero delta). Returning false means
      # "cannot reset safely": the original error is re-raised instead of retrying.
      def call(context:, max: MAX_RETRIES, before_retry: nil)
        attempts = 0
        begin
          attempts += 1
          yield
        rescue StandardError => e
          # Never retry inside an open transaction (the caller's own, or a
          # test's): the rollback has not completed and a retry would double-apply.
          raise unless enabled? && deadlock?(e)
          raise if transaction_open? || attempts > max

          Rails.logger.warn("[redmine_my_rules][deadlock] retry context=#{context} attempt=#{attempts}/#{max} error=#{e.class}")
          sleep(delay(attempts))
          raise if before_retry && before_retry.call == false

          retry
        end
      end
    end
  end
end

# frozen_string_literal: true

module RedmineMyRules
  module Services
    # Runs one request under READ COMMITTED on MySQL/MariaDB (opt-in).
    #
    # Why: InnoDB's default REPEATABLE READ fixes a transaction's read snapshot
    # at its first plain SELECT. A row lock taken afterwards (budget_position_lock)
    # waits for the other request, but the SUM that follows still reads the OLD
    # snapshot, so the allocation check misses what the other request committed
    # and an overrun passes. Measured on InnoDB: with a prior read the second
    # request saw 600 instead of 1000; with READ COMMITTED it saw 1000. Even
    # `SUM ... FOR UPDATE` did not help, because its sub-select still reads the
    # snapshot. READ COMMITTED is therefore the fix, not more locking.
    #
    # It is applied per session around the controller action and restored in
    # `ensure`, so pooled connections never keep it. Never changes anything while
    # a transaction is open, on other adapters (PostgreSQL already defaults to
    # READ COMMITTED), or when the binary log is STATEMENT (MySQL rejects writes
    # under READ COMMITTED there).
    module IsolationGuard
      READ_COMMITTED = 'READ COMMITTED'
      LEVEL_QUERIES = ['SELECT @@transaction_isolation', 'SELECT @@tx_isolation'].freeze

      module_function

      def enabled?
        Configuration.setting('budget_read_committed').to_s == '1'
      end

      def connection
        ::ActiveRecord::Base.connection
      end

      def mysql_family?(conn)
        conn.adapter_name.to_s.downcase.match?(/mysql|maria/)
      end

      # "REPEATABLE-READ" (server) -> "REPEATABLE READ" (SET syntax)
      def normalize(level)
        level.to_s.tr('-', ' ').strip.upcase
      end

      def current_level(conn)
        LEVEL_QUERIES.each do |sql|
          value = conn.select_value(sql)
          return normalize(value) if value
        rescue StandardError
          next
        end
        nil
      end

      # false when writes under READ COMMITTED would be rejected by the server.
      def binlog_safe?(conn)
        return true unless conn.select_value('SELECT @@log_bin').to_i == 1

        conn.select_value('SELECT @@binlog_format').to_s.upcase != 'STATEMENT'
      rescue StandardError
        false
      end

      def log(level, message)
        Rails.logger.public_send(level, "[redmine_my_rules][isolation] #{message}")
      end

      # Yields with READ COMMITTED applied when enabled and safe; always yields.
      def call(context:)
        return yield unless enabled?

        conn = connection
        return yield unless mysql_family?(conn)
        return yield if conn.transaction_open?

        previous = current_level(conn)
        return yield if previous.nil? || previous == READ_COMMITTED

        unless binlog_safe?(conn)
          log(:warn, "skipped context=#{context}: binlog_format=STATEMENT rejects READ COMMITTED writes")
          return yield
        end

        conn.execute("SET SESSION TRANSACTION ISOLATION LEVEL #{READ_COMMITTED}")
        begin
          yield
        ensure
          restore(conn, previous, context)
        end
      end

      def restore(conn, previous, context)
        conn.execute("SET SESSION TRANSACTION ISOLATION LEVEL #{previous}")
      rescue StandardError => e
        # A connection left in READ COMMITTED is not corrupt, but it must not be
        # reused silently: drop it so the pool opens a fresh one.
        log(:error, "restore_failed context=#{context} class=#{e.class} message=#{e.message.inspect}")
        conn.disconnect! if conn.respond_to?(:disconnect!)
      end

      # One warning per process when the row lock is on but nothing protects the
      # snapshot. Diagnostic only; never raises and never blocks a save.
      def advise_once
        return if @advised
        return if enabled?

        level = current_level(connection)
        @advised = true
        return unless level == 'REPEATABLE READ'

        log(:warn, 'budget_position_lock is on while the database uses REPEATABLE READ and budget_read_committed is off: ' \
                   'the uncached allocation check can read a stale snapshot after the lock. Enable budget_read_committed or ' \
                   'cached_budget_validation, and run the concurrency test from docs/CONCURRENCY_TEST_AR.md.')
      rescue StandardError
        @advised = true
        nil
      end
    end
  end
end

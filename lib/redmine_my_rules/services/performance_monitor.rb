# frozen_string_literal: true
require 'json'
require 'fileutils'
module RedmineMyRules
  module Services
    # Per-worker rule metrics, shared between Passenger workers through small
    # JSON files. Besides timing it records, for every rule execution: SQL query
    # count and SQL time, slow queries attributed to the rule, lock errors
    # (deadlock / lock wait), process memory, and per project / tracker totals.
    # No financial values or user names are stored: SQL literals are stripped.
    module PerformanceMonitor
      LIMIT = 100
      SCOPE_LIMIT = 200
      SLOW_LIMIT = 20
      FLUSH_INTERVAL = 5
      TTL = 3600
      DEFAULT_SLOW_QUERY_MS = 200
      # Pseudo-rule row: the whole save of one issue, from the first before_save
      # callback to the end of the last after_save callback (SQL of the save
      # itself, the rules and the financial refresh together).
      SAVE_ROW = 'حفظ البند كاملاً (إجمالي)'
      LOCK_ERROR = /deadlock|lock wait timeout|could not obtain lock/i.freeze
      ROW_KEYS = %i[count failures total_ms queries sql_ms lock_errors].freeze
      MAX_KEYS = %i[max_ms max_queries].freeze
      @mutex = Mutex.new
      @rows = {}
      @scopes = {}
      @slow = []
      @pid = Process.pid
      @last_flush = 0
      @subscribed = false

      def self.directory
        Rails.root.join('tmp', 'amanat_performance')
      end

      def self.enabled?
        RedmineMyRules::Configuration.setting('performance_monitor').to_s == '1'
      end

      def self.slow_query_ms
        value = RedmineMyRules::Configuration.setting('slow_query_ms').to_i
        value.positive? ? value : DEFAULT_SLOW_QUERY_MS
      end

      def self.alert_ms
        RedmineMyRules::Configuration.setting('performance_alert_ms').to_i
      end

      # Removes literals so stored SQL never carries data values.
      def self.normalize_sql(sql)
        sql.to_s.gsub(/'(?:[^'\\]|\\.)*'/, '?').gsub(/\b\d+(?:\.\d+)?\b/, '?').gsub(/\s+/, ' ')[0, 300]
      end

      def self.rss_kb
        File.read('/proc/self/statm').split[1].to_i * 4
      rescue StandardError
        nil
      end

      def self.subscribe!
        return if @subscribed
        return unless defined?(ActiveSupport::Notifications)

        @subscribed = true
        ActiveSupport::Notifications.subscribe('sql.active_record') do |_name, started, finished, _id, payload|
          trackers = [Thread.current[:amanat_perf_query], Thread.current[:amanat_perf_save]].compact
          next if trackers.empty?
          next if %w[SCHEMA TRANSACTION].include?(payload[:name].to_s) || payload[:cached]

          ms = ((finished - started) * 1000).round
          trackers.each do |tracker|
            tracker[:queries] += 1
            tracker[:sql_ms] += ms
            tracker[:slowest] = { ms: ms, sql: payload[:sql] } if ms > (tracker.dig(:slowest, :ms) || -1)
          end
        end
      end

      # Call before a rule runs; returns nil when monitoring is off.
      def self.start
        return unless enabled?

        subscribe!
        token = { at: Process.clock_gettime(Process::CLOCK_MONOTONIC), queries: 0, sql_ms: 0, slowest: nil, rss: rss_kb }
        Thread.current[:amanat_perf_query] = token
        token
      rescue StandardError
        nil
      end

      # Whole-save measurement. start_save is called before the first callback of
      # an issue save, finish_save after the last one. Rules inside are still
      # measured on their own; this adds the total (all SQL of the save).
      def self.start_save
        return unless enabled?

        subscribe!
        Thread.current[:amanat_perf_save] = { at: Process.clock_gettime(Process::CLOCK_MONOTONIC), queries: 0, sql_ms: 0, slowest: nil }
      rescue StandardError
        nil
      end

      def self.finish_save(object, success)
        token = Thread.current[:amanat_perf_save]
        Thread.current[:amanat_perf_save] = nil
        return unless token

        elapsed = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - token[:at]) * 1000).round
        record(SAVE_ROW, elapsed, success, queries: token[:queries], sql_ms: token[:sql_ms],
                                           slowest: token[:slowest], scopes: [])
      rescue StandardError
        nil
      end

      # Call from `ensure` after a rule ran. `object` supplies project/tracker.
      def self.finish(token, name, success, object: nil, error: nil)
        return unless token

        Thread.current[:amanat_perf_query] = nil
        elapsed = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - token[:at]) * 1000).round
        record(name, elapsed, success,
               queries: token[:queries], sql_ms: token[:sql_ms], slowest: token[:slowest],
               lock_error: error && error.message.to_s.match?(LOCK_ERROR),
               scopes: scopes_for(object))
      rescue StandardError
        nil
      end

      def self.scopes_for(object)
        return [] unless object.respond_to?(:project_id) && object.respond_to?(:tracker_id)

        ["project:#{object.project_id}", "tracker:#{object.tracker_id}"]
      end

      def self.blank_row
        { count: 0, failures: 0, total_ms: 0, max_ms: 0, queries: 0, sql_ms: 0, max_queries: 0, lock_errors: 0 }
      end

      def self.record(name, elapsed, success, queries: 0, sql_ms: 0, slowest: nil, lock_error: false, scopes: [])
        return unless enabled?

        @mutex.synchronize do
          if @pid != Process.pid
            @pid = Process.pid
            @rows = {}
            @scopes = {}
            @slow = []
            @last_flush = 0
          end
          if @rows.key?(name) || @rows.size < LIMIT
            row = (@rows[name] ||= blank_row)
            row[:count] += 1
            row[:failures] += 1 unless success
            row[:lock_errors] += 1 if lock_error
            row[:total_ms] += elapsed
            row[:queries] += queries
            row[:sql_ms] += sql_ms
            row[:max_ms] = [row[:max_ms], elapsed].max
            row[:max_queries] = [row[:max_queries], queries].max
          end
          scopes.each do |key|
            next if !@scopes.key?(key) && @scopes.size >= SCOPE_LIMIT

            entry = (@scopes[key] ||= { count: 0, total_ms: 0, queries: 0 })
            entry[:count] += 1
            entry[:total_ms] += elapsed
            entry[:queries] += queries
          end
          if slowest && slowest[:ms] >= slow_query_ms
            @slow << { rule: name, ms: slowest[:ms], sql: normalize_sql(slowest[:sql]), at: Time.now.to_i }
            @slow = @slow.sort_by { |item| -item[:ms] }.first(SLOW_LIMIT)
          end
          warn_if_slow(name, elapsed)
          now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          if now - @last_flush >= FLUSH_INTERVAL
            @last_flush = now
            flush
          end
        end
      rescue StandardError
        nil
      end

      def self.warn_if_slow(name, elapsed)
        limit = alert_ms
        return unless limit.positive? && elapsed >= limit

        Rails.logger.warn("[redmine_my_rules][performance_alert] rule=#{name} elapsed_ms=#{elapsed} limit_ms=#{limit}")
      end

      def self.flush
        FileUtils.mkdir_p(directory, mode: 0700)
        target = directory.join("#{@pid}.json")
        temporary = directory.join("#{@pid}.tmp")
        payload = { 'rows' => @rows, 'scopes' => @scopes, 'slow' => @slow, 'rss_kb' => rss_kb }
        File.open(temporary, 'w', 0600) { |file| file.write(JSON.generate(payload)) }
        File.rename(temporary, target)
      end

      # Backward compatible: files written by older builds are a bare row hash.
      def self.normalize_payload(parsed)
        return { 'rows' => {}, 'scopes' => {}, 'slow' => [], 'rss_kb' => nil } unless parsed.is_a?(Hash)
        return parsed if parsed.key?('rows')

        { 'rows' => parsed, 'scopes' => {}, 'slow' => [], 'rss_kb' => nil }
      end

      # Live rows use symbol keys, JSON files use strings.
      def self.num(source, key)
        (source[key.to_s] || source[key.to_sym] || 0).to_i
      end

      def self.merge_rows(all, rows)
        rows.each do |name, source|
          next unless source.is_a?(Hash)

          row = (all[name] ||= blank_row)
          ROW_KEYS.each { |key| row[key] += num(source, key) }
          MAX_KEYS.each { |key| row[key] = [row[key], num(source, key)].max }
        end
      end

      def self.merge_scopes(all, scopes)
        scopes.each do |key, source|
          next unless source.is_a?(Hash)

          entry = (all[key] ||= { count: 0, total_ms: 0, queries: 0 })
          %i[count total_ms queries].each { |field| entry[field] += num(source, field) }
        end
      end

      # Full cross-worker view: rows, scopes (project/tracker), slow queries, memory.
      def self.report
        own = @mutex.synchronize do
          if @pid == Process.pid
            { 'rows' => @rows.transform_values(&:dup), 'scopes' => @scopes.transform_values(&:dup),
              'slow' => @slow.map(&:dup), 'rss_kb' => rss_kb }
          else
            normalize_payload(nil)
          end
        end
        result = { rows: {}, scopes: {}, slow: [], memory: {} }
        absorb(result, Process.pid, own)
        Dir.glob(directory.join('*.json')).each do |path|
          next if File.basename(path) == "#{Process.pid}.json"
          next if Time.now - File.mtime(path) > TTL

          absorb(result, File.basename(path, '.json'), normalize_payload(JSON.parse(File.read(path))))
        rescue Errno::ENOENT, JSON::ParserError
          next
        end
        result[:slow] = result[:slow].sort_by { |item| -item[:ms] }.first(SLOW_LIMIT)
        result
      end

      def self.absorb(result, pid, payload)
        merge_rows(result[:rows], payload['rows'] || {})
        merge_scopes(result[:scopes], payload['scopes'] || {})
        Array(payload['slow']).each do |item|
          next unless item.is_a?(Hash)

          result[:slow] << { rule: item['rule'] || item[:rule], ms: (item['ms'] || item[:ms]).to_i,
                             sql: item['sql'] || item[:sql], at: (item['at'] || item[:at]).to_i }
        end
        result[:memory][pid.to_s] = payload['rss_kb'] if payload['rss_kb']
      end

      # Kept for existing callers (rows only).
      def self.snapshot
        report[:rows]
      end

      # Best-effort view of sessions waiting on locks. Returns nil if unsupported.
      def self.db_lock_snapshot(connection = ActiveRecord::Base.connection)
        adapter = connection.adapter_name.to_s.downcase
        if adapter.include?('mysql')
          rows = connection.select_rows('SELECT trx_state, COUNT(*), COALESCE(MAX(TIMESTAMPDIFF(SECOND, trx_wait_started, NOW())), 0) FROM information_schema.innodb_trx GROUP BY trx_state')
          rows.map { |state, count, wait| { state: state, count: count.to_i, max_wait_s: wait.to_i } }
        elsif adapter.include?('postgres')
          rows = connection.select_rows('SELECT mode, COUNT(*), 0 FROM pg_locks WHERE NOT granted GROUP BY mode')
          rows.map { |mode, count, _| { state: "waiting #{mode}", count: count.to_i, max_wait_s: 0 } }
        end
      rescue StandardError
        nil
      end

      def self.average(row, key = :total_ms)
        row[:count].to_i.zero? ? 0 : (row[key].to_f / row[:count]).round(2)
      end

      # Percentage change per rule between a stored baseline and the current rows.
      # Both arguments are { name => row }. Returns [[name, before_avg, after_avg, pct]].
      def self.compare(before, after)
        names = (before.keys | after.keys)
        names.filter_map do |name|
          b = before[name] || before[name.to_s]
          a = after[name] || after[name.to_s]
          next unless b && a

          b_avg = average(symbolize(b))
          a_avg = average(symbolize(a))
          pct = b_avg.zero? ? nil : (((a_avg - b_avg) / b_avg) * 100).round(1)
          [name, b_avg, a_avg, pct]
        end.sort_by { |_n, _b, _a, pct| -(pct || 0) }
      end

      # Like compare, but for time, query count and SQL time together.
      # [[name, { time: [b, a, pct], queries: [b, a, pct], sql_ms: [b, a, pct] }]]
      # Averages are per execution; pct is nil when the baseline is zero.
      def self.compare_metrics(before, after)
        metrics = { time: :total_ms, queries: :queries, sql_ms: :sql_ms }
        (before.keys | after.keys).filter_map do |name|
          b = before[name] || before[name.to_s]
          a = after[name] || after[name.to_s]
          next unless b && a

          b = symbolize(b)
          a = symbolize(a)
          values = metrics.transform_values do |key|
            b_avg = average(b, key)
            a_avg = average(a, key)
            [b_avg, a_avg, b_avg.zero? ? nil : (((a_avg - b_avg) / b_avg) * 100).round(1)]
          end
          [name, values]
        end.sort_by { |_name, values| -(values[:time][2] || 0) }
      end

      # { workers:, total_kb:, max_kb: } from { pid => rss_kb }.
      def self.memory_summary(memory)
        values = (memory || {}).values.map(&:to_i).select(&:positive?)
        { workers: values.size, total_kb: values.sum, max_kb: values.max || 0 }
      end

      # Before/after memory with the percentage change of the total.
      def self.compare_memory(before, after)
        b = memory_summary(before)
        a = memory_summary(after)
        pct = b[:total_kb].zero? ? nil : (((a[:total_kb] - b[:total_kb]).to_f / b[:total_kb]) * 100).round(1)
        { before: b, after: a, pct: pct }
      end

      def self.symbolize(row)
        row.each_with_object({}) { |(key, value), out| out[key.to_sym] = value }
      end
    end
  end
end

# frozen_string_literal: true
module RedmineMyRules
  module Services
    module PerformanceMonitor
      LIMIT = 100
      @mutex = Mutex.new
      @rows = {}
      def self.record(name, elapsed, success)
        return unless RedmineMyRules::Configuration.setting('performance_monitor').to_s == '1'
        @mutex.synchronize do
          return if !@rows.key?(name) && @rows.size >= LIMIT
          row = (@rows[name] ||= {count: 0, failures: 0, total_ms: 0, max_ms: 0})
          row[:count] += 1
          row[:failures] += 1 unless success
          row[:total_ms] += elapsed
          row[:max_ms] = [row[:max_ms], elapsed].max
        end
      rescue StandardError
        nil
      end
      def self.snapshot
        @mutex.synchronize { @rows.transform_values(&:dup) }
      end
    end
  end
end

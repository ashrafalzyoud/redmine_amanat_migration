# frozen_string_literal: true
require 'json'
require 'fileutils'
module RedmineMyRules
  module Services
    module PerformanceMonitor
      LIMIT = 100
      FLUSH_INTERVAL = 5
      TTL = 3600
      @mutex = Mutex.new
      @rows = {}
      @pid = Process.pid
      @last_flush = 0
      def self.directory
        Rails.root.join('tmp', 'amanat_performance')
      end
      def self.record(name, elapsed, success)
        return unless RedmineMyRules::Configuration.setting('performance_monitor').to_s == '1'
        @mutex.synchronize do
          if @pid != Process.pid
            @pid = Process.pid
            @rows = {}
            @last_flush = 0
          end
          return if !@rows.key?(name) && @rows.size >= LIMIT
          row = (@rows[name] ||= {count: 0, failures: 0, total_ms: 0, max_ms: 0})
          row[:count] += 1
          row[:failures] += 1 unless success
          row[:total_ms] += elapsed
          row[:max_ms] = [row[:max_ms], elapsed].max
          now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          if now - @last_flush >= FLUSH_INTERVAL
            @last_flush = now
            flush
          end
        end
      rescue StandardError
        nil
      end
      def self.flush
        FileUtils.mkdir_p(directory, mode: 0700)
        target = directory.join("#{@pid}.json")
        temporary = directory.join("#{@pid}.tmp")
        File.open(temporary, 'w', 0600) { |file| file.write(JSON.generate(@rows)) }
        File.rename(temporary, target)
      end
      def self.snapshot
        own = @mutex.synchronize { @pid == Process.pid ? @rows.transform_values(&:dup) : {} }
        all = own
        Dir.glob(directory.join('*.json')).each do |path|
          next if File.basename(path) == "#{Process.pid}.json"
          next if Time.now - File.mtime(path) > TTL
          JSON.parse(File.read(path)).each do |name, source|
            next unless source.is_a?(Hash)
            row = (all[name] ||= {count: 0, failures: 0, total_ms: 0, max_ms: 0})
            %i[count failures total_ms].each { |key| row[key] += source.fetch(key.to_s, 0).to_i }
            row[:max_ms] = [row[:max_ms], source.fetch('max_ms', 0).to_i].max
          end
        rescue Errno::ENOENT, JSON::ParserError
          next
        end
        all
      end
    end
  end
end

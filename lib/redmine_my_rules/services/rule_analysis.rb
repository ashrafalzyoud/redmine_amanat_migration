# frozen_string_literal: true

module RedmineMyRules
  module Services
    # Static analysis of workflow scripts: which custom fields a rule reads and
    # writes, which trackers it targets, and which pairs of rules really
    # conflict. A conflict is an order-dependent interaction between two
    # rules that can both fire on the same event and tracker, not merely two
    # rules that mention the same field. Fields passed through configuration
    # helpers (e.g. tender_field_id(:observed)) are not visible to this scan.
    module RuleAnalysis
      WRITE_HASH = /custom_field_values\s*=\s*\{([^}]*)\}/m.freeze
      WRITE_ONE = /custom_field_value\(\s*(\d+)\s*\)\s*=(?![=~>])/.freeze
      READ = /(?:custom_field_value|custom_value_for)\s*\(\s*(\d+)\s*\)/.freeze
      TRACKERS = /\[([\d,\s]+)\]\.include\?\(\s*(?:@issue\.|self\.)?tracker_id\s*\)/.freeze
      Info = Struct.new(:key, :name, :event, :topic, :position, :sequence, :reads, :writes, :trackers, keyword_init: true)

      def self.scan(source)
        writes = source.scan(WRITE_HASH).flat_map { |(body)| body.scan(/(\d+)\s*=>/).flatten }
        writes += source.scan(WRITE_ONE).flatten
        writes = writes.map(&:to_i).uniq.sort
        stripped = source.gsub(WRITE_ONE) { '' }
        reads = stripped.scan(READ).flatten.map(&:to_i).uniq.sort
        trackers = source.scan(TRACKERS).flatten.flat_map { |list| list.split(',').map(&:strip).reject(&:empty?).map(&:to_i) }.uniq.sort
        { reads: reads, writes: writes, trackers: trackers }
      end

      # manifest: array of workflow hashes. read_source: ->(relative_path) { source }.
      def self.infos(manifest, read_source:, topic_for: nil)
        manifest.flat_map do |workflow|
          workflow.fetch('events', {}).map do |event, path|
            scanned = scan(read_source.call(path).to_s)
            topic = topic_for ? topic_for.call(workflow, path) : workflow.fetch('topic', 'shared')
            Info.new(key: workflow.fetch('key'), name: workflow.fetch('name'), event: event, topic: topic,
                     position: workflow.fetch('position', 0), sequence: workflow.fetch('sequence', 0), **scanned)
          end
        end
      end

      def self.overlap?(a, b)
        a.empty? || b.empty? || a.intersect?(b)
      end

      # infos: Info list already limited to rules enabled for one project, in
      # execution order. Returns conflicts per event.
      def self.conflicts(infos)
        infos.group_by(&:event).flat_map do |event, list|
          list.each_with_index.flat_map do |first, i|
            list[(i + 1)..].filter_map do |second|
              next unless overlap?(first.trackers, second.trackers)

              both = first.writes & second.writes
              stale = (first.reads & second.writes) - first.writes
              next if both.empty? && stale.empty?

              { event: event, first: first.name, second: second.name,
                write_write: both, stale_read: stale }
            end
          end
        end
      end

      # Relationship map: field id => rules that read / write it, and the
      # trackers each rule targets.
      def self.relationship_map(infos)
        fields = Hash.new { |hash, key| hash[key] = { readers: [], writers: [] } }
        infos.each do |info|
          info.reads.each { |id| fields[id][:readers] << info.name }
          info.writes.each { |id| fields[id][:writers] << info.name }
        end
        trackers = infos.each_with_object(Hash.new { |h, k| h[k] = [] }) do |info, out|
          info.trackers.each { |id| out[id] << info.name }
        end
        { fields: fields.sort.to_h, trackers: trackers.sort.to_h }
      end

      # Search / filter for the manager screen. All criteria optional.
      def self.filter(infos, text: nil, event: nil, field: nil, tracker: nil, enabled_keys: nil)
        infos.select do |info|
          next false if text.to_s.strip != '' && !info.name.include?(text.to_s.strip)
          next false if event.to_s != '' && info.event != event.to_s
          next false if field.to_i.positive? && !(info.reads + info.writes).include?(field.to_i)
          next false if tracker.to_i.positive? && !info.trackers.empty? && !info.trackers.include?(tracker.to_i)
          next false if enabled_keys && !enabled_keys.include?(info.key)

          true
        end
      end
    end
  end
end

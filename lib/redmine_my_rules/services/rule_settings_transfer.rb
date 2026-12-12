# frozen_string_literal: true
require 'json'
require 'time'

module RedmineMyRules
  module Services
    # Pure operations over the stored rules data hash (see ProjectRuleSettings):
    # export/import, copy between projects, comparison, version history with
    # rollback, execution-order overrides and per-rule field triggers. Every
    # method takes the data hash and returns a new one; persistence stays in
    # ProjectRuleSettings.
    module RuleSettingsTransfer
      FORMAT = 'amanat-rules-settings'
      FORMAT_VERSION = 1
      HISTORY_LIMIT = 20

      Result = Struct.new(:data, :applied, :ignored, keyword_init: true)

      def self.project_rules(data, project_id)
        selected = (data['project_rules'] || {})[project_id.to_s]
        ProjectRuleSettings.normalize_keys(selected) unless selected.nil?
      end

      # nil project_ids = every project that has an explicit selection.
      def self.export(data, valid_keys:, project_ids: nil)
        rules = (data['project_rules'] || {}).select { |id, _| project_ids.nil? || project_ids.map(&:to_s).include?(id.to_s) }
        payload = {
          'format' => FORMAT, 'version' => FORMAT_VERSION, 'exported_at' => Time.now.utc.iso8601,
          'project_rules' => rules.transform_values { |keys| ProjectRuleSettings.normalize_keys(keys) & valid_keys },
          'rule_order' => data['rule_order'] || {},
          'rule_options' => data['rule_options'] || {}
        }
        JSON.pretty_generate(payload)
      end

      # Unknown rule keys are dropped and reported. Missing project ids are
      # accepted as is; mode :merge keeps projects absent from the file.
      def self.import(data, json, valid_keys:, mode: :merge, include_order: true)
        parsed = JSON.parse(json)
        raise ArgumentError, 'ملف غير صالح: الصيغة غير معروفة' unless parsed.is_a?(Hash) && parsed['format'] == FORMAT
        raise ArgumentError, 'إصدار الملف أحدث من المدعوم' if parsed['version'].to_i > FORMAT_VERSION

        ignored = []
        incoming = (parsed['project_rules'] || {}).each_with_object({}) do |(id, keys), out|
          raise ArgumentError, "رقم مشروع غير صالح: #{id}" unless id.to_s.match?(/\A\d+\z/)

          selected = ProjectRuleSettings.normalize_keys(keys)
          ignored.concat(selected - valid_keys)
          out[id.to_s] = selected & valid_keys
        end
        copy = deep_copy(data)
        copy['project_rules'] = mode == :replace ? {} : (copy['project_rules'] || {})
        incoming.each { |id, keys| copy['project_rules'][id] = keys }
        if include_order
          copy['rule_order'] = sanitize_order(parsed['rule_order'], valid_keys)
          copy['rule_options'] = sanitize_options(parsed['rule_options'], valid_keys)
        end
        Result.new(data: copy, applied: incoming.keys, ignored: ignored.uniq)
      rescue JSON::ParserError
        raise ArgumentError, 'ملف JSON غير صالح'
      end

      def self.copy(data, from:, to:, user_id: nil, valid_keys: nil)
        source = project_rules(data, from)
        raise ArgumentError, 'المشروع المصدر ليس له اختيار صريح للقواعد' if source.nil?

        keys = valid_keys ? Array(source) & valid_keys : Array(source)
        copy = deep_copy(data)
        Array(to).map(&:to_s).reject { |id| id == from.to_s }.each do |id|
          record_history(copy, id, keys, user_id: user_id, note: "نسخ من مشروع #{from}")
          copy['project_rules'] ||= {}
          copy['project_rules'][id] = keys.dup
        end
        copy
      end

      # keys: arrays of rule keys (nil = project uses defaults, supplied by caller).
      def self.compare(keys_a, keys_b)
        a = Array(keys_a)
        b = Array(keys_b)
        { only_a: a - b, only_b: b - a, common: a & b }
      end

      def self.record_history(data, project_id, new_keys, user_id: nil, note: nil)
        data['rule_history'] ||= {}
        list = (data['rule_history'][project_id.to_s] ||= [])
        previous = project_rules(data, project_id)
        list.unshift('at' => Time.now.utc.iso8601, 'user_id' => user_id, 'note' => note,
                     'keys' => Array(previous), 'explicit' => !previous.nil?, 'new_keys' => Array(new_keys).map(&:to_s))
        data['rule_history'][project_id.to_s] = list.first(HISTORY_LIMIT)
        data
      end

      def self.history(data, project_id)
        ((data['rule_history'] || {})[project_id.to_s] || [])
      end

      # Restores the selection that existed before history entry `index`.
      # The rollback is itself recorded, so it can be undone.
      def self.rollback(data, project_id, index, user_id: nil)
        entry = history(data, project_id)[index.to_i]
        raise ArgumentError, 'إصدار غير موجود' unless entry

        copy = deep_copy(data)
        record_history(copy, project_id, entry['keys'], user_id: user_id, note: "تراجع عن تعديل #{entry['at']}")
        if entry['explicit']
          copy['project_rules'] ||= {}
          copy['project_rules'][project_id.to_s] = ProjectRuleSettings.normalize_keys(entry['keys'])
        else
          (copy['project_rules'] || {}).delete(project_id.to_s)
        end
        copy
      end

      # Global execution-order overrides: rule key => integer. Lower runs first.
      def self.set_order(data, order, valid_keys:)
        copy = deep_copy(data)
        copy['rule_order'] = sanitize_order(order, valid_keys)
        copy
      end

      # Per-rule trigger: run (before_save) only when one of these custom
      # fields changed. Empty list removes the restriction.
      def self.set_trigger(data, key, field_ids, valid_keys:)
        raise ArgumentError, 'قاعدة غير معروفة' unless valid_keys.include?(key.to_s)

        copy = deep_copy(data)
        options = (copy['rule_options'] ||= {})
        ids = Array(field_ids).map(&:to_i).select(&:positive?).uniq
        if ids.empty?
          options.delete(key.to_s)
        else
          options[key.to_s] = (options[key.to_s] || {}).merge('only_when_fields_change' => ids)
        end
        copy
      end

      def self.sanitize_order(order, valid_keys)
        (order || {}).each_with_object({}) do |(key, value), out|
          out[key.to_s] = value.to_i if valid_keys.include?(key.to_s) && value.to_s.match?(/\A-?\d+\z/)
        end
      end

      def self.sanitize_options(options, valid_keys)
        (options || {}).each_with_object({}) do |(key, value), out|
          next unless valid_keys.include?(key.to_s) && value.is_a?(Hash)

          ids = Array(value['only_when_fields_change']).map(&:to_i).select(&:positive?).uniq
          out[key.to_s] = { 'only_when_fields_change' => ids } unless ids.empty?
        end
      end

      def self.deep_copy(data)
        Marshal.load(Marshal.dump(data || {}))
      end
    end
  end
end

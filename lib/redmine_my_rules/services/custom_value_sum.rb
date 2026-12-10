# frozen_string_literal: true

module RedmineMyRules
  module Services
    # Sums a numeric custom field in SQL without instantiating every issue.
    class CustomValueSum
      def self.call(scope:, field_id:)
        CustomValue
          .where(customized_type: 'Issue', customized_id: scope.reselect('issues.id'), custom_field_id: field_id)
          .sum(Arel.sql("CAST(NULLIF(value, '') AS DECIMAL(20, 3))"))
          .to_d
      end

      def self.call_many(scope:, field_ids:)
        ids = Array(field_ids).map(&:to_i).uniq
        return {} if ids.empty?

        sums = CustomValue.where(customized_type: 'Issue', customized_id: scope.reselect('issues.id'), custom_field_id: ids)
                           .group(:custom_field_id)
                           .sum(Arel.sql("CAST(NULLIF(value, '') AS DECIMAL(20, 3))"))
        ids.each_with_object({}) { |id, result| result[id] = sums.fetch(id, 0).to_d }
      end
    end
  end
end

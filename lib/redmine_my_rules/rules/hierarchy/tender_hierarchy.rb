# frozen_string_literal: true

module RedmineMyRules
  module Rules
    module Hierarchy
      # Validates the tender tree: tender -> settlement/trust -> company -> payment.
      # Settlement and trust issues may be created without a parent first, then linked to a tender.
      class TenderHierarchy
        def self.validate(issue)
          tender_trackers = Configuration.tender_tracker_ids(:item)
          settlement_trackers = Configuration.tender_tracker_ids(:settlement)
          trust_trackers = Configuration.tender_tracker_ids(:trust)
          company_tracker = Configuration.tender_tracker_id(:company)
          payment_tracker = Configuration.tender_tracker_id(:payment)
          settlement_or_trust = settlement_trackers | trust_trackers
          tracker_id = issue.tracker_id.to_i
          parent = issue.parent
          parent_tracker = (parent&.tracker_id || 0).to_i
          grandparent_tracker = (parent&.parent&.tracker_id || 0).to_i

          message = if settlement_or_trust.include?(tracker_id) && parent && !tender_trackers.include?(parent_tracker)
                      'خلل في هيكلية العطاء: يجب ربط بند التسديد أو الأمانات ببند عطاء.'
                    elsif tracker_id == company_tracker && !(parent && settlement_or_trust.include?(parent_tracker) && tender_trackers.include?(grandparent_tracker))
                      'خلل في هيكلية العطاء: يجب أن تكون شركة العطاءات تحت بند تسديد أو أمانات مرتبط ببند عطاء.'
                    elsif tracker_id == payment_tracker && !(parent && parent_tracker == company_tracker)
                      'خلل في هيكلية العطاء: يجب أن يكون بند الدفعة تحت شركة العطاءات.'
                    elsif parent && tender_trackers.include?(parent_tracker) && !settlement_or_trust.include?(tracker_id)
                      'خلل في هيكلية العطاء: أبناء بند العطاء يجب أن يكونوا بنود تسديد أو أمانات.'
                    elsif parent && settlement_or_trust.include?(parent_tracker) && tracker_id != company_tracker
                      'خلل في هيكلية العطاء: أبناء بند التسديد أو الأمانات يجب أن يكونوا شركة عطاءات.'
                    elsif parent && parent_tracker == company_tracker && tracker_id != payment_tracker
                      'خلل في هيكلية العطاء: أبناء شركة العطاءات يجب أن يكونوا بنود دفعات.'
                    elsif parent && parent_tracker == payment_tracker
                      'خلل في هيكلية العطاء: بند الدفعة لا يقبل بنوداً تحته.'
                    end
          issue.errors.add(:base, message) if message
        end
      end
    end
  end
end

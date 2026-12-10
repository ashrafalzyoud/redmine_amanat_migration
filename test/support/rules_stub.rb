# frozen_string_literal: true

# Minimal stand-in for RedmineMyRules::Configuration for Amanat unit tests that
# run without Redmine. The unified plugin reads the trust tracker list from the
# rules settings (never from tracker names), so tests declare which tracker IDs
# count as Amanat trust trackers.
unless defined?(RedmineMyRules::Configuration)
  module RedmineMyRules
    module Configuration
      TRUST_IDS = [4, 5, 9, 200, 201, 202, 203, 204, 205, 206, 207, 213, 222, 400, 401, 8001, 8002, 8003].freeze
      class << self
        attr_writer :trust_ids
        def trust_ids = (@trust_ids || TRUST_IDS)
        def tender_tracker_ids(role) = role.to_sym == :trust ? trust_ids : []
        def tender_field_id(role)
          { observed: 68, referral: 294, paid: 292, unpaid: 293, submitted: 239, savings: 295 }.fetch(role.to_sym)
        end
        def id(category, name)
          { 'trackers' => { 'tender_financial_position' => 184, 'tender_annual_reserve' => 212 } }.fetch(category.to_s).fetch(name.to_s)
        end
      end
    end
  end
end

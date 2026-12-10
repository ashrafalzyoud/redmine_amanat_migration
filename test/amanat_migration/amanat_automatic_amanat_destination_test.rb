# frozen_string_literal: true
require_relative '../support/rules_stub'
require 'minitest/autorun'
require_relative '../../lib/redmine_amanat_migration/configuration'
module RedmineAmanatMigration
  class AutoDestinationTest < Minitest::Test
    Tracker = Struct.new(:id,:name)
    Project = Struct.new(:trackers,:name)
    Tender = Struct.new(:subject)
    IssueStub = Struct.new(:project,:tracker,:parent,:subject)
    def test_two_types_always_require_user_selection_even_with_tender_match
      trackers = [Tracker.new(1,'بند تسديد'), Tracker.new(4,'أمانات صيانة الطرق'),
                  Tracker.new(5,'أمانات توريدات الأدوية')]
      issue = IssueStub.new(Project.new(trackers,'العطاءات'), trackers[0],
                            Tender.new('عطاء صيانة الطرق'), 'بند تسديد المرحلة الأولى')
      assert_equal [4,5], Configuration.amanat_tracker_candidates(issue).map(&:id).sort
      assert_raises(ConfigurationError) { Configuration.amanat_tracker_for(issue,{}) }
      assert_equal 4, Configuration.amanat_tracker_for(issue, {'selected_amanat_tracker_id'=>'4'}).id
      assert_equal 5, Configuration.amanat_tracker_for(issue, {'selected_amanat_tracker_id'=>'5'}).id
    end

    def test_stale_global_selection_does_not_override_user_choice
      trackers = [Tracker.new(1,'بند تسديد'), Tracker.new(4,'أمانات صيانة الطرق'),
                  Tracker.new(5,'أمانات توريدات الأدوية')]
      issue = IssueStub.new(Project.new(trackers,'العطاءات'), trackers[0], Tender.new('عطاء الأدوية'), 'مرحلة 1')
      assert_raises(ConfigurationError) do
        Configuration.amanat_tracker_for(issue, {'amanat_target_tracker_id'=>'4'})
      end
      assert_equal 5, Configuration.amanat_tracker_for(issue, {'amanat_target_tracker_id'=>'4',
        'selected_amanat_tracker_id'=>'5'}).id
    end
    def test_user_case_logistics_2026_ignores_saved_global_tracker_201
      trackers = [Tracker.new(12, 'بند تسديد'),
                  Tracker.new(206, 'أمانات مديرية الإسناد اللوجيستي')]
      issue = IssueStub.new(Project.new(trackers, 'عطاءات مديرية الاسناد اللوجستي 2026'),
                            trackers[0], Tender.new('سويتر مشمع مطري (اسود + كحلي ) للضباط'),
                            'سويتر مشمع مطري (اسود + كحلي ) للضباط')
      assert_equal 206, Configuration.amanat_tracker_for(issue,
                            {'amanat_target_tracker_id' => '201'}).id
    end
    def test_selected_type_must_be_from_same_project
      trackers = [Tracker.new(12,'بند تسديد'), Tracker.new(201,'أمانات مستلزمات طبية'),
                  Tracker.new(206,'أمانات مديرية الإسناد اللوجيستي')]
      issue = IssueStub.new(Project.new(trackers,'عطاءات عامة'), trackers[0],
                            Tender.new('عطاء اسناد لوجستي'), 'سويتر للضباط')
      assert_raises(ConfigurationError) do
        Configuration.amanat_tracker_for(issue, {'selected_amanat_tracker_id'=>'999'})
      end
      assert_raises(ConfigurationError) do
        Configuration.amanat_tracker_for(issue, {'selected_amanat_tracker_id'=>'12'})
      end
      assert_equal 206, Configuration.amanat_tracker_for(issue, {'selected_amanat_tracker_id'=>'206'}).id
    end
    def test_ambiguous_project_ignores_stale_global_override
      trackers = [Tracker.new(12, 'بند تسديد'), Tracker.new(201, 'أمانات مواد تموين'),
                  Tracker.new(206, 'أمانات أجهزة فنية')]
      issue = IssueStub.new(Project.new(trackers, 'العطاءات'), trackers[0],
                            Tender.new('عطاء عام'), 'بند عام')
      assert_raises(ConfigurationError) do
        Configuration.amanat_tracker_for(issue, {'amanat_target_tracker_id' => '201'})
      end
    end
    def test_no_available_amanat_tracker_stops_even_if_saved_setting_matches_non_amanat
      trackers = [Tracker.new(12, 'بند تسديد'), Tracker.new(201, 'شركة')]
      issue = IssueStub.new(Project.new(trackers, 'العطاءات'), trackers[0],
                            Tender.new('عطاء عام'), 'بند عام')
      RedmineMyRules::Configuration.trust_ids = [4, 5, 206] # 201 is NOT a trust tracker here
      assert_raises(ConfigurationError) do
        Configuration.amanat_tracker_for(issue, {'amanat_target_tracker_id' => '201'})
      end
    ensure
      RedmineMyRules::Configuration.trust_ids = nil
    end
    def test_single_candidate_autoselects_and_rejects_foreign_choice
      trackers = [Tracker.new(12,'بند تسديد'), Tracker.new(206,'أمانات إسناد')]
      issue = IssueStub.new(Project.new(trackers,'العطاءات'), trackers[0], Tender.new('عطاء'), 'بند')
      assert_equal 206, Configuration.amanat_tracker_for(issue, {'amanat_target_tracker_id'=>'201'}).id
      assert_raises(ConfigurationError) do
        Configuration.amanat_tracker_for(issue, {'selected_amanat_tracker_id'=>'201'})
      end
    end
    def test_no_random_destination_if_two_types_ambiguous
      trackers = [Tracker.new(1,'بند تسديد'), Tracker.new(4,'أمانات أدوية'),
                  Tracker.new(5,'أمانات طرق')]
      issue = IssueStub.new(Project.new(trackers,'عطاء عام'), trackers[0],Tender.new('عطاء عام'),'بند عام')
      assert_raises(ConfigurationError) { Configuration.amanat_tracker_for(issue,{}) }
    end
  end
end


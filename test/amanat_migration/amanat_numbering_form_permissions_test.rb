# frozen_string_literal: true
require 'minitest/autorun'
require_relative '../../lib/redmine_amanat_migration/configuration'
require_relative '../../lib/redmine_amanat_migration/numbering_form'

module RedmineAmanatMigration
  class NumberingFormPermissionsTest < Minitest::Test
    UserDouble = Struct.new(:admin, :granted, :called_permission, :called_project) do
      def admin? = admin
      def allowed_to?(permission, project)
        self.called_permission = permission
        self.called_project = project
        granted
      end
    end
    FieldDouble = Struct.new(:field_format, :possible_values_options)

    def test_role_controls_permission_even_with_stale_admin_only_setting
      project = Object.new
      config = {'enabled' => '1', 'admin_only' => '1'}
      granted = UserDouble.new(false, true)
      denied = UserDouble.new(false, false)
      assert Configuration.role_allowed?(granted, project, config)
      assert_equal :perform_amanat_migration, granted.called_permission
      assert_same project, granted.called_project
      refute Configuration.role_allowed?(denied, project, config)
      assert Configuration.role_allowed?(UserDouble.new(true, false), project, config)
      refute Configuration.role_allowed?(granted, project, config.merge('enabled' => '0'))
    end

    def test_options_use_database_keys_not_display_labels
      field = FieldDouble.new('enumeration', [['شركة', 701], ['شركة ثانية', 702]])
      assert_equal [['شركة', '701'], ['شركة ثانية', '702']], NumberingForm.choices(field)
      plain = FieldDouble.new('list', ['أول', 'ثاني'])
      assert_equal [['أول', 'أول'], ['ثاني', 'ثاني']], NumberingForm.choices(plain)
    end

    def test_commitment_format_does_not_fake_list_as_text
      assert NumberingForm.text_compatible?(FieldDouble.new('string', []))
      assert NumberingForm.text_compatible?(FieldDouble.new('int', []))
      refute NumberingForm.text_compatible?(FieldDouble.new('enumeration', []))
      refute NumberingForm.text_compatible?(FieldDouble.new('list', []))
    end

    def test_server_route_authorization_present_for_choice_screen
      path = File.expand_path('../../init.rb', __dir__)
      init = File.read(path, encoding: 'UTF-8')
      assert_match(/permission :perform_amanat_migration.*select_destination/m, init)
      assert_includes init, "Nader Al-Smadi"
      assert_includes init, "Hussien Daradkeh"
      controller = File.read(File.expand_path('../../app/controllers/amanat_migrations_controller.rb', __dir__), encoding: 'UTF-8')
      assert_includes controller, 'find_item_and_check_access, only: %i[preview select_destination preview_selection create]'
      engine = File.read(File.expand_path('../../lib/redmine_amanat_migration/engine.rb', __dir__), encoding: 'UTF-8')
      assert_includes engine, 'Configuration.role_allowed?'
    end
  end
end


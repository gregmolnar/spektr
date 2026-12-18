require "test_helper"

class JsonEntityEscapeTest < Minitest::Test

  def test_it_fails_with_insecure_config
    code = <<-CODE
     Rails.application.configure do
      config.active_support.escape_html_entities_in_json = false
     end
    CODE
    app = Spektr::App.new(checks: [Spektr::Checks::JsonEntityEscape])
    config = Spektr::Targets::Base.new("production.rb", code)
    app.production_config = config
    check = Spektr::Checks::JsonEntityEscape.new(app, config)
    check.run
    assert_equal 1, app.warnings.size
  end

  def test_it_fails_when_disabled_in_initializer
    code = <<-CODE
      # frozen_string_literal: true
      ActiveSupport::JSON::Encoding::escape_html_entities_in_json = false
    CODE
    app = Spektr::App.new(checks: [Spektr::Checks::JsonEntityEscape])
    config = Spektr::Targets::Base.new("html_entities.rb", code)
    check = Spektr::Checks::JsonEntityEscape.new(app, config)
    check.run
    assert_equal 1, app.warnings.size
  end

  def test_it_reports_disabling_through_active_support
    code = <<~CODE
      ActiveSupport.escape_html_entities_in_json = false
      ActiveSupport.escape_html_entities_in_json = true
    CODE
    app = Spektr::App.new(checks: [Spektr::Checks::JsonEntityEscape])
    config = Spektr::Targets::Base.new("html_entities.rb", code)
    Spektr::Checks::JsonEntityEscape.new(app, config).run
    assert_equal [1], app.warnings.map { |warning| warning.location.start_line }
  end
end

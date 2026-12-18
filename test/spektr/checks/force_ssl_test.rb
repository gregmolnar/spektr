require "test_helper"

class ForceSslTest < Minitest::Test
  def test_warns_high_when_force_ssl_is_false
    code = <<~RUBY
      Rails.application.configure do
        config.force_ssl = false
      end
    RUBY

    assert_equal [[2, :high]], warnings_for(code)
  end

  def test_warns_medium_when_force_ssl_is_missing
    code = <<~RUBY
      Rails.application.configure do
        config.cache_classes = true
      end
    RUBY

    assert_equal [[nil, :medium]], warnings_for(code)
  end

  def test_no_warning_when_force_ssl_is_true
    code = <<~RUBY
      Rails.application.configure do
        config.force_ssl = true
      end
    RUBY

    assert_empty warnings_for(code)
  end

  def test_no_warning_when_force_ssl_is_dynamic
    code = <<~RUBY
      Rails.application.configure do
        config.force_ssl = ENV.fetch("FORCE_SSL", "true") == "true"
      end
    RUBY

    assert_empty warnings_for(code)
  end

  def test_no_warning_when_force_ssl_is_enabled_in_application_rb
    prod_code = <<~RUBY
      Rails.application.configure do
        config.cache_classes = true
      end
    RUBY
    app_code = <<~RUBY
      module MyApp
        class Application < Rails::Application
          config.force_ssl = true
        end
      end
    RUBY

    app = Spektr::App.new(checks: [Spektr::Checks::ForceSsl])
    app.production_config = Spektr::Targets::Config.new("config/environments/production.rb", prod_code)
    app.config_files << Spektr::Targets::Base.new("config/application.rb", app_code)
    app.scan!

    assert_empty app.warnings
  end

  private

  def warnings_for(code)
    app = Spektr::App.new(checks: [Spektr::Checks::ForceSsl])
    app.production_config = Spektr::Targets::Config.new("config/environments/production.rb", code)
    app.scan!
    app.warnings.map { |w| [w.location&.start_line, w.confidence] }
  end
end

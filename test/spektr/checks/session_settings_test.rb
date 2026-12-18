require "test_helper"

class SessionSettingsTest < Minitest::Test
  def test_detects_insecure_session_store_options
    code = <<~RUBY
      Rails.application.config.session_store :cookie_store,
        key: "_app_session",
        httponly: false,
        secure: false,
        same_site: :none
    RUBY

    assert_equal [[3, :high], [4, :high], [5, :medium]], warnings_for(code)
  end

  def test_detects_session_options_assignments
    code = <<~RUBY
      ActionController::Base.session_options = { http_only: false, secure: false }
      Rails.application.config.session_options[:httponly] = false
      Rails.application.config.session_options[:secure] = false
      Rails.application.config.session_options[:same_site] = "None"
    RUBY

    assert_equal [[1, :high], [1, :high], [2, :high], [3, :high], [4, :medium]], warnings_for(code)
  end

  def test_detects_disabled_cookies_same_site_protection
    code = <<~RUBY
      Rails.application.configure do
        config.action_dispatch.cookies_same_site_protection = :none
        config.action_dispatch.cookies_same_site_protection = nil
        config.action_dispatch.cookies_same_site_protection = false
      end
    RUBY

    assert_equal [[2, :medium], [3, :medium], [4, :medium]], warnings_for(code, target_class: Spektr::Targets::Config)
  end

  def test_ignores_secure_session_settings
    code = <<~RUBY
      Rails.application.config.session_store :cookie_store,
        key: "_app_session",
        httponly: true,
        secure: Rails.env.production?,
        same_site: :lax
      config.action_dispatch.cookies_same_site_protection = :strict
    RUBY

    assert_empty warnings_for(code)
  end

  private

  def warnings_for(code, target_class: Spektr::Targets::Base, path: "config/initializers/session_store.rb")
    app = Spektr::App.new(checks: [Spektr::Checks::SessionSettings])
    target = target_class.new(path, code)
    Spektr::Checks::SessionSettings.new(app, target).run
    app.warnings.map { |w| [w.location&.start_line, w.confidence] }.sort
  end
end

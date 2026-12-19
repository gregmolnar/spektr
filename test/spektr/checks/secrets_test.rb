require "test_helper"

class SecretsTest < Minitest::Test
  def test_detects_provider_tokens_and_private_keys
    aws_key = ["AKIA", "IOSFODNN7EXAMPLE"].join
    gh_token = ["ghp", "1234567890abcdefghijklmnopqrstuvwxyz"].join("_")
    stripe_key = ["sk", "live", "000000000000000000000000"].join("_")
    pem_header = ["-----BEGIN ", "RSA PRIVATE KEY-----"].join

    code = <<~RUBY
      AWS_KEY = "#{aws_key}"
      GH_TOKEN = "#{gh_token}"
      STRIPE = "#{stripe_key}"
      PEM = "#{pem_header}\\nMIIE..."
    RUBY

    assert_equal [[1, :high], [2, :high], [3, :high], [4, :high]], warnings_for(code)
  end

  def test_detects_rails_secret_token_and_secret_key_base
    code = <<~RUBY
      Rails.application.config.secret_key_base = "9a8b7c6d5e4f3a2b1c0d9e8f7a6b5c4d3e2f1a0b"
      Rails.application.config.secret_token = "1f2e3d4c5b6a7980a1b2c3d4e5f6a7b8c9d0e1f2"
    RUBY

    assert_equal [[1, :high], [2, :high]], warnings_for(code)
  end

  def test_detects_hardcoded_secret_constants
    code = <<~RUBY
      API_SECRET = "9f8e7d6c5b4a3210fedcba9876543210"
      SIGNING_KEY = ENV.fetch("SIGNING_KEY")
      WEBHOOK_SECRET = "change_me_in_production_please"
      API_KEY = "short"
    RUBY

    assert_equal [[1, :medium]], warnings_for(code)
  end

  def test_ignores_env_lookups_and_safe_strings
    code = <<~RUBY
      Rails.application.config.secret_key_base = ENV["SECRET_KEY_BASE"]
      TOKEN = Rails.application.credentials.api_token
      HEADER = "X-Api-Key"
    RUBY

    assert_empty warnings_for(code)
  end

  private

  def warnings_for(code)
    app = Spektr::App.new(checks: [Spektr::Checks::Secrets])
    target = Spektr::Targets::Base.new("config/initializers/secrets.rb", code)
    Spektr::Checks::Secrets.new(app, target).run
    app.warnings.map { |w| [w.location&.start_line, w.confidence] }.sort
  end
end

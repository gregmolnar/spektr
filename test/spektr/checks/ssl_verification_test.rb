require "test_helper"

class SslVerificationTest < Minitest::Test
  def test_detects_openssl_verify_none
    code = <<~RUBY
      class ApiClient
        def fetch
          http = Net::HTTP.new("example.com", 443)
          http.use_ssl = true
          http.verify_mode = OpenSSL::SSL::VERIFY_NONE
          http.verify_mode = ::OpenSSL::SSL::VERIFY_NONE
          http.verify_mode = OpenSSL::SSL::VERIFY_PEER
        end
      end
    RUBY

    assert_equal [[5, :high], [6, :high]], warnings_for(code)
  end

  def test_detects_verify_mode_zero
    code = <<~RUBY
      http.verify_mode = 0
      http.verify_mode = 1
    RUBY

    assert_equal [[1, :high]], warnings_for(code)
  end

  def test_detects_ssl_verify_options_and_setters
    code = <<~RUBY
      HTTParty.get("https://example.com", verify_ssl: false)
      RestClient::Request.execute(url: url, ssl_verify: false)
      Excon.get("https://example.com", ssl_verify_peer: false)
      Faraday.new(url: "https://example.com", ssl: { verify: false })
      conn.ssl.verify = false
      client.ssl_verify = false
      config.action_mailer.smtp_settings = { openssl_verify_mode: "none" }
      config.action_mailer.smtp_settings = { openssl_verify_mode: :none }
    RUBY

    assert_equal [
      [1, :high], [2, :high], [3, :high], [4, :high],
      [5, :high], [6, :high], [7, :high], [8, :high]
    ], warnings_for(code)
  end

  def test_ignores_safe_ssl_settings_and_unrelated_verify
    code = <<~RUBY
      HTTParty.get("https://example.com", verify_ssl: true)
      Faraday.new(url: "https://example.com", ssl: { verify: true })
      JWT.decode(token, nil, false, verify: false)
      config.action_mailer.smtp_settings = { openssl_verify_mode: "peer" }
      http.verify_mode = OpenSSL::SSL::VERIFY_PEER
    RUBY

    assert_empty warnings_for(code)
  end

  private

  def warnings_for(code, target_class: Spektr::Targets::Base, path: "lib/api_client.rb")
    app = Spektr::App.new(checks: [Spektr::Checks::SslVerification])
    target = target_class.new(path, code)
    Spektr::Checks::SslVerification.new(app, target).run
    app.warnings.map { |w| [w.location&.start_line, w.confidence] }.sort
  end
end

require "test_helper"
require_relative "check_helper"

class SessionManipulationTest < Minitest::Test
  include CheckHelper

  def test_detects_user_input_as_session_key_or_merge
    code = <<~RUBY
      class SessionsController < ApplicationController
        def create
          session[params[:key]] = params[:value]
          session.store(params[:key], "1")
          session.merge!(params[:data])
          session.update(params[:data])
        end
      end
    RUBY

    assert_equal [
      [3, :high], [4, :high], [5, :high], [6, :high]
    ], controller_warnings(Spektr::Checks::SessionManipulation, code)
  end

  def test_ignores_static_session_keys_and_allowlisted_keys
    code = <<~RUBY
      class SessionsController < ApplicationController
        ALLOWED_KEYS = %w[locale theme].freeze

        def create
          session[:user_id] = params[:id]
          session["return_to"] = params[:url]
          return unless ALLOWED_KEYS.include?(params[:key])
          session[params[:key]] = params[:value]
        end
      end
    RUBY

    assert_empty controller_warnings(Spektr::Checks::SessionManipulation, code)
  end
end

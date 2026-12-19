require "test_helper"
require_relative "check_helper"

class SkipBeforeActionTest < Minitest::Test
  include CheckHelper

  def test_flags_csrf_and_auth_skips_without_only
    code = <<~RUBY
      class ApiController < ApplicationController
        skip_before_action :verify_authenticity_token
        skip_before_action :verify_authenticity_token, except: [:create]
        skip_before_action :authenticate_user!
        skip_before_filter :require_login, except: [:destroy]
      end
    RUBY

    assert_equal [
      [2, :high],
      [3, :medium],
      [4, :medium],
      [5, :medium]
    ], controller_warnings(Spektr::Checks::SkipBeforeAction, code)
  end

  def test_allows_skips_with_only_and_non_auth_filters
    code = <<~RUBY
      class PagesController < ApplicationController
        skip_before_action :verify_authenticity_token, only: [:webhook]
        skip_before_action :authenticate_user!, only: [:index, :show]
        skip_before_action :set_locale
      end
    RUBY

    assert_empty controller_warnings(Spektr::Checks::SkipBeforeAction, code)
  end
end

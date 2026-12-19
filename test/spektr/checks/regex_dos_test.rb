require "test_helper"
require_relative "check_helper"

class RegexDosTest < Minitest::Test
  include CheckHelper

  def test_detects_interpolated_regex_and_regexp_new
    code = <<~RUBY
      class SearchController < ApplicationController
        def index
          text.match(/\#{params[:query]}/i)
          Regexp.new(params[:pattern])
          Regexp.compile(params[:pattern])
        end
      end
    RUBY

    assert_equal [[3, :medium], [4, :medium], [5, :medium]],
                 controller_warnings(Spektr::Checks::RegexDos, code)
  end

  def test_ignores_regexp_escape_and_static_regexes
    code = <<~RUBY
      class SearchController < ApplicationController
        def index
          escaped = Regexp.escape(params[:query])
          text.match(/\#{escaped}/i)
          text.match(/\#{Regexp.quote(params[:query])}/)
          Regexp.new(Regexp.escape(params[:pattern]))
          Regexp.new("^[a-z]+$")
        end
      end
    RUBY

    assert_empty controller_warnings(Spektr::Checks::RegexDos, code)
  end
end

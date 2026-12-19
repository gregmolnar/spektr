require "test_helper"
require_relative "check_helper"

class PathnameTraversalTest < Minitest::Test
  include CheckHelper

  def test_detects_rails_root_and_pathname_join_with_user_input
    code = <<~RUBY
      class DownloadsController < ApplicationController
        def show
          Rails.root.join("uploads", params[:file])
          Rails.public_path.join(params[:path])
          Pathname.new("/var/data").join(params[:name])
          Pathname("/var/data").join(params[:name])
          base = Rails.root.join("files")
          base.join(params[:file])
        end
      end
    RUBY

    assert_equal [
      [3, :high], [4, :high], [5, :high], [6, :high], [8, :high]
    ], controller_warnings(Spektr::Checks::PathnameTraversal, code)
  end

  def test_ignores_safe_join_basename_and_allowlisted_input
    code = <<~RUBY
      class DownloadsController < ApplicationController
        ALLOWED = %w[report.pdf summary.pdf].freeze

        def show
          Rails.root.join("uploads", File.basename(params[:file]))
          Rails.root.join("uploads", "static.pdf")
          [params[:a], params[:b]].join("/")
          if ALLOWED.include?(params[:file])
            Rails.root.join("uploads", params[:file])
          end
        end
      end
    RUBY

    assert_empty controller_warnings(Spektr::Checks::PathnameTraversal, code)
  end
end

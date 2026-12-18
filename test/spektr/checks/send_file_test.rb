require "test_helper"
require_relative "check_helper"

class SendFileTest < Minitest::Test
  include CheckHelper

  def test_user_supplied_paths
    code = <<~'RUBY'
      class DownloadsController < ApplicationController
        def show
          send_file params[:path]
          send_file "#{Rails.root}/files/#{params[:name]}"
          send_file Rails.root.join("files", params[:name])
          send_file File.join("files", params[:name])
          path = Rails.root.join("files", params[:name])
          send_file path, disposition: "attachment"
        end
      end
    RUBY
    assert_equal [3, 4, 5, 6, 8].map { |line| [line, :high] },
      controller_warnings(Spektr::Checks::SendFile, code, path: "app/controllers/downloads_controller.rb")
  end

  def test_file_names_and_fixed_paths_are_safe
    code = <<~'RUBY'
      class DownloadsController < ApplicationController
        def show
          send_file Rails.root.join("files", File.basename(params[:name]))
          send_file "#{Rails.root}/files/#{File.basename(params[:name])}"
          send_file Rails.root.join("files", "report.pdf"), filename: params[:filename]
          send_data params[:data], filename: "report.csv"
          send_file Download.find(params[:id]).path
        end
      end
    RUBY
    assert_equal [], controller_warnings(Spektr::Checks::SendFile, code, path: "app/controllers/downloads_controller.rb")
  end
end

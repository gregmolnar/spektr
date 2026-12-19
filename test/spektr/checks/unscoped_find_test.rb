require "test_helper"
require_relative "check_helper"

class UnscopedFindTest < Minitest::Test
  include CheckHelper

  def test_detects_unscoped_find_and_find_by_id
    code = <<~RUBY
      class DocumentsController < ApplicationController
        def show
          @doc = Document.find(params[:id])
          @doc2 = Document.find_by(id: params[:id])
          @doc3 = Document.find_by!(id: params[:id])
        end
      end
    RUBY

    assert_equal [[3, :low], [4, :low], [5, :low]],
                 controller_warnings(Spektr::Checks::UnscopedFind, code)
  end

  def test_ignores_scoped_finds_and_non_user_input
    code = <<~RUBY
      class DocumentsController < ApplicationController
        def show
          @doc = current_user.documents.find(params[:id])
          @doc2 = Document.where(account: current_account).find(params[:id])
          @doc3 = Document.find_by(id: params[:id], user: current_user)
          @doc4 = Document.find(1)
          Find.find(params[:dir]) { |p| p }
        end
      end
    RUBY

    assert_empty controller_warnings(Spektr::Checks::UnscopedFind, code)
  end
end

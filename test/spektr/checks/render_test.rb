require "test_helper"
require_relative "check_helper"

class RenderTest < Minitest::Test
  include CheckHelper

  def test_user_supplied_render_paths
    code = <<~'RUBY'
      class PagesController < ApplicationController
        def show
          render params[:page]
          render template: params[:template]
          render partial: "pages/#{params[:section]}"
          render file: "pages/#{params[:page]}"
          render action: params[:action_name]
          html = render_to_string(params[:page], layout: false)
          page = params[:page]
          render page
        end
      end
    RUBY
    assert_equal [[3, :high], [4, :high], [5, :medium], [6, :high], [7, :high], [8, :high], [10, :high]],
      controller_warnings(Spektr::Checks::Render, code)
  end

  def test_paths_checked_in_a_callback_are_safe
    code = <<~'RUBY'
      class PagesController < ApplicationController
        before_action :find_page

        def show
          render @page
        end

        def edit
          render @draft
        end

        private

        def find_page
          id = params[:id]
          raise ActionController::RoutingError, "Not found" unless PAGES.include?(id)
          @page = id
          @draft = params[:draft]
        end
      end
    RUBY
    assert_equal [[9, :high]], controller_warnings(Spektr::Checks::Render, code)
  end

  def test_fixed_render_paths_are_safe
    code = <<~'RUBY'
      class PagesController < ApplicationController
        PAGES = %w[about contact].freeze

        def show
          render :show
          render "pages/about"
          render partial: "pages/section", locals: { title: params[:title] }
          render json: params[:data]
          render plain: params[:text]
          render PAGES.include?(params[:page]) ? params[:page] : "about"
        end

        def guarded
          head :not_found and return unless PAGES.include?(params[:page])

          render params[:page]
        end
      end
    RUBY
    assert_equal [], controller_warnings(Spektr::Checks::Render, code)
  end
end

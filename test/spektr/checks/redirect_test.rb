require "test_helper"

class RedirectTest < Minitest::Test
  def warnings(code, config: nil)
    app = Spektr::App.new(checks: [Spektr::Checks::Redirect])
    app.models << Spektr::Targets::Model.new("app/models/post.rb", "class Post < ApplicationRecord; end")
    app.config_files << Spektr::Targets::Base.new("config/application.rb", config) if config
    controller = Spektr::Targets::Controller.new("app/controllers/sessions_controller.rb", code)
    app.controllers << controller
    app.scan!
    app.warnings.map { |warning| [warning.location.start_line, warning.confidence] }.sort
  end

  def controller(body)
    "class SessionsController < ApplicationController\n#{body}\nend\n"
  end

  def test_user_supplied_urls
    code = controller(<<~'RUBY')
      def create
        redirect_to params[:return_to]
        redirect_to "https://#{params[:host]}/dashboard"
        redirect_to "//#{params[:path]}"
        redirect_to "https://example.com#{params[:path]}"
        redirect_to post_url(@post, host: params[:host])
        redirect_to params.to_unsafe_h.merge(action: :index)
        redirect_back fallback_location: params[:back]
        redirect_back_or_to params[:return_to]
        redirect_to request.referer
      end
    RUBY
    assert_equal [3, 4, 5, 6, 7, 8, 9, 10].map { |line| [line, :high] } + [[11, :medium]], warnings(code)
  end

  def test_safe_redirects
    code = controller(<<~'RUBY')
      def create
        redirect_to root_path
        redirect_to post_path(params[:id])
        redirect_to Post.find(params[:id])
        redirect_to [:admin, Post.find(params[:id])]
        redirect_to "/posts/#{params[:id]}"
        redirect_to "?page=#{params[:page]}"
        redirect_to "https://example.com/search?q=#{params[:q]}"
        redirect_to url_from(params[:return_to]) || root_path
        redirect_to action: :show, id: params[:id]
        redirect_to params.permit(:page).merge(only_path: true)
        redirect_to root_path, notice: params[:message]
        redirect_to notice: "saved"
      end
    RUBY
    assert_equal [], warnings(code)
  end

  def test_rails_7_raises_on_open_redirects
    code = controller(<<~'RUBY')
      def create
        redirect_to params[:return_to]
        redirect_to params[:return_to], allow_other_host: true
      end
    RUBY
    defaults = "module App\n  class Application < Rails::Application\n    config.load_defaults 7.1\n  end\nend\n"
    assert_equal [[4, :high]], warnings(code, config: defaults)

    disabled = "#{defaults}Rails.application.config.action_controller.raise_on_open_redirects = false\n"
    assert_equal [[3, :high], [4, :high]], warnings(code, config: disabled)
  end
end

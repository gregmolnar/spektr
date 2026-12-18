require "test_helper"

class XssTest < Minitest::Test
  def setup
    @app = Spektr::App.new(root: RAILS_6_1_ROOT, checks: [Spektr::Checks::Xss])
  end

  def test_it_fails_with_unescaped_user_input
    @app.load
    @app.rails_version = Gem::Version.new "2.3.1"
    @app.scan!
    assert_equal 9, @app.warnings.size
  end

  def test_translations_escaped_values_and_json_are_not_reported
    view = <<~ERB
      <%= raw t("views.pagination.first") %>
      <%= raw h(params[:name]) %>
      <%= @post.to_json.html_safe %>
      <%= raw sanitize(@post.body) %>
      <%= "<b>static</b>".html_safe %>
    ERB
    assert_equal [], warning_messages(view)
  end

  def test_model_attributes_from_lookups_are_reported
    view = <<~ERB
      <%= @post.body.html_safe %>
      <% @comments.each do |comment| %><%= raw comment.body %><% end %>
      <%= raw params[:name] %>
    ERB
    assert_equal [
      [1, "Cross-Site Scripting: Unescaped model attribute body"],
      [2, "Cross-Site Scripting: Unescaped model attribute body"],
      [3, "Cross-Site Scripting: Unescaped user input"]
    ], warning_messages(view)
  end

  def test_to_json_is_reported_when_json_escaping_is_disabled
    config = "Rails.application.configure { config.active_support.escape_html_entities_in_json = false }"
    assert_equal [[1, "Cross-Site Scripting: Unescaped user input"]],
                 warning_messages("<%= params.to_json.html_safe %>", config: config)
  end

  private

  def warning_messages(view, config: nil)
    app = Spektr::App.new(checks: [Spektr::Checks::Xss])
    app.models << Spektr::Targets::Model.new("app/models/post.rb", "class Post < ApplicationRecord; end")
    app.models << Spektr::Targets::Model.new("app/models/comment.rb", "class Comment < ApplicationRecord; end")
    app.production_config = Spektr::Targets::Config.new("config/environments/production.rb", config) if config
    app.controllers << Spektr::Targets::Controller.new("app/controllers/posts_controller.rb", <<~RUBY)
      class PostsController < ApplicationController
        def show
          @post = Post.find(params[:id])
          @comments = @post.comments
        end
      end
    RUBY
    app.views << Spektr::Targets::View.new("app/views/posts/show.html.erb", view)
    app.scan!
    app.warnings.map { |warning| [warning.location.start_line, warning.message] }.sort
  end
end

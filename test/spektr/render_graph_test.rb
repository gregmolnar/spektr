require "test_helper"

class RenderGraphTest < Minitest::Test
  POST_MODEL = { "app/models/post.rb" => "class Post < ApplicationRecord; end" }.freeze

  # Scans files (path => source) with the XSS check and returns
  # "path:line message" for each warning.
  def xss(files)
    app = Spektr::App.new(checks: [Spektr::Checks::Xss])
    files.each do |path, code|
      case path
      when %r{app/controllers/} then app.controllers << Spektr::Targets::Controller.new(path, code)
      when %r{app/models/} then app.models << Spektr::Targets::Model.new(path, code)
      when %r{app/views/} then app.views << Spektr::Targets::View.new(path, code)
      else app.app_files << Spektr::Targets::Base.new(path, code)
      end
    end
    app.scan!
    app.warnings.map { |warning| "#{warning.path}:#{warning.location.start_line} #{warning.message.split(': ').last}" }.sort
  end

  def test_instance_variables_from_parent_controller_callbacks
    assert_equal ["app/views/admin/users/index.html.erb:1 Unescaped user input"], xss(
      "app/controllers/admin/base_controller.rb" => <<~RUBY,
        module Admin
          class BaseController < ApplicationController
            before_action { @title = params[:title] }
            before_action :set_banner

            private

            def set_banner
              @banner = params[:banner]
            end
          end
        end
      RUBY
      "app/controllers/admin/users_controller.rb" => <<~RUBY,
        module Admin
          class UsersController < BaseController
            def index; end
          end
        end
      RUBY
      "app/views/admin/users/index.html.erb" => "<%= raw @banner %>\n"
    )
  end

  def test_instance_variables_from_included_concerns
    assert_equal ["app/views/posts/index.html.erb:1 Unescaped user input"], xss(
      "app/controllers/concerns/searchable.rb" => <<~RUBY,
        module Searchable
          extend ActiveSupport::Concern
          included { before_action :set_query }

          def set_query
            @query = params[:q]
          end
        end
      RUBY
      "app/controllers/posts_controller.rb" => <<~RUBY,
        class PostsController < ApplicationController
          include Searchable
          def index; end
        end
      RUBY
      "app/views/posts/index.html.erb" => "<%= raw @query %>\n"
    )
  end

  def test_multi_word_controllers_map_to_underscored_view_directories
    assert_equal ["app/views/user_sessions/new.html.erb:1 Unescaped user input"], xss(
      "app/controllers/user_sessions_controller.rb" => <<~RUBY,
        class UserSessionsController < ApplicationController
          def new
            @return_to = params[:return_to]
          end
        end
      RUBY
      "app/views/user_sessions/new.html.erb" => "<%= raw @return_to %>\n"
    )
  end

  def test_explicit_render_of_another_template
    assert_equal ["app/views/posts/edit.html.erb:1 Unescaped user input"], xss(
      "app/controllers/posts_controller.rb" => <<~RUBY,
        class PostsController < ApplicationController
          def edit
            @error = "none"
          end

          def update
            @error = params[:error]
            render :edit
          end
        end
      RUBY
      "app/views/posts/edit.html.erb" => "<%= raw @error %>\n"
    )
  end

  def test_layouts_see_the_instance_variables_of_the_controllers_using_them
    assert_equal ["app/views/layouts/admin.html.erb:1 Unescaped user input"], xss(
      "app/controllers/admin_controller.rb" => <<~RUBY,
        class AdminController < ApplicationController
          layout "admin"
          def index
            @flash_html = params[:flash]
          end
        end
      RUBY
      "app/controllers/home_controller.rb" => <<~RUBY,
        class HomeController < ApplicationController
          def index
            @flash_html = params[:flash]
          end
        end
      RUBY
      "app/views/layouts/admin.html.erb" => "<%= raw @flash_html %>\n",
      # only AdminController uses the admin layout, and nothing assigns @flash_html
      # for this one
      "app/views/layouts/other.html.erb" => "<%= raw @flash_html %>\n"
    )
  end

  def test_partials_rendered_from_layouts_see_parent_controller_variables
    assert_equal ["app/views/layouts/_scripts.html.erb:1 Unescaped model attribute script"], xss(POST_MODEL.merge(
      "app/controllers/public_controller.rb" => <<~RUBY,
        class PublicController < ApplicationController
          layout "portal"
          before_action :set_post

          def set_post
            @post = Post.find_by(slug: params[:slug])
          end
        end
      RUBY
      "app/controllers/public/articles_controller.rb" => <<~RUBY,
        class Public::ArticlesController < PublicController
          def show; end
        end
      RUBY
      "app/views/layouts/portal.html+plain.erb" => "<%= render 'layouts/scripts' %>\n",
      "app/views/layouts/_scripts.html.erb" => "<%= @post.script.html_safe %>\n"
    ))
  end

  def test_partial_locals
    assert_equal [
      "app/views/posts/_comment.html.erb:1 Unescaped model attribute body",
      "app/views/posts/_row.html.erb:1 Unescaped user input",
      "app/views/posts/_row.html.erb:2 Unescaped user input",
      "app/views/posts/_thing.html.erb:1 Unescaped user input",
      "app/views/posts/_title.html.erb:1 Unescaped user input"
    ], xss(POST_MODEL.merge(
      "app/controllers/posts_controller.rb" => <<~RUBY,
        class PostsController < ApplicationController
          def show
            @post = Post.find(params[:id])
            @items = params[:items]
          end
        end
      RUBY
      "app/views/posts/show.html.erb" => <<~ERB,
        <%= render "row", item: params[:item], safe: "x" %>
        <%= render partial: "posts/title", locals: { title: params[:title] } %>
        <%= render partial: "thing", collection: @items, as: :entry %>
        <%= render partial: "comment", collection: @post.comments %>
      ERB
      "app/views/posts/_row.html.erb" => "<%= raw item %>\n<%= raw item.strip %>\n<%= raw safe %>\n",
      "app/views/posts/_title.html.erb" => "<%= raw title %>\n",
      "app/views/posts/_thing.html.erb" => "<%= raw entry %>\n",
      "app/views/posts/_comment.html.erb" => "<%= raw comment.body %>\n"
    ))
  end

  def test_mailer_views
    assert_equal [
      "app/views/user_mailer/comment_notification.html.erb:1 Unescaped model attribute body",
      "app/views/user_mailer/welcome.html.erb:1 Unescaped user input"
    ], xss(POST_MODEL.merge(
      "app/models/comment.rb" => <<~RUBY,
        class Comment < ApplicationRecord
          after_create { UserMailer.comment_notification(self).deliver_later }
        end
      RUBY
      "app/controllers/signups_controller.rb" => <<~RUBY,
        class SignupsController < ApplicationController
          def create
            UserMailer.with(name: params[:name]).welcome.deliver_later
          end
        end
      RUBY
      "app/mailers/user_mailer.rb" => <<~RUBY,
        class UserMailer < ApplicationMailer
          def welcome
            @name = params[:name]
          end

          def comment_notification(comment)
            @comment = comment
          end
        end
      RUBY
      "app/views/user_mailer/welcome.html.erb" => "<%= raw @name %>\n",
      "app/views/user_mailer/comment_notification.html.erb" => "<%= raw @comment.body %>\n"
    ))
  end

  def test_instance_variables_of_unrelated_controllers_do_not_leak
    assert_equal [], xss(
      "app/controllers/search_controller.rb" => <<~RUBY,
        class SearchController < ApplicationController
          def index
            @title = params[:q]
          end
        end
      RUBY
      "app/controllers/home_controller.rb" => <<~RUBY,
        class HomeController < ApplicationController
          def index
            @title = "Home"
          end
        end
      RUBY
      "app/views/home/index.html.erb" => "<%= raw @title %>\n"
    )
  end
end

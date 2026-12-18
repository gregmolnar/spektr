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
      when %r{app/views/}, /\.(erb|haml|slim)\z/ then app.views << Spektr::Targets::View.new(path, code)
      when %r{app/mailers/} then app.app_files << Spektr::Targets::Base.new(path, code)
      else app.app_files << Spektr::Targets::Base.new(path, code)
      end
    end
    app.scan!
    app.warnings.map { |warning| "#{warning.path}:#{warning.location.start_line} #{warning.message.split(': ').last}" }.sort
  end

  def test_instance_variables_from_parent_controller_callbacks
    assert_equal ["app/views/admin/users/index.html.erb:1 Unescaped user input",
                  "app/views/admin/users/index.html.erb:2 Unescaped user input"], xss(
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
      "app/views/admin/users/index.html.erb" => "<%= raw @banner %>\n<%= raw @title %>\n"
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
  def test_actions_inherited_from_parent_controllers_render_their_templates
    assert_equal ["app/views/posts/index.html.erb:1 Unescaped user input"], xss(
      "app/controllers/posts_controller.rb" => <<~RUBY,
        class PostsController < ApplicationController
          def index
            @query = params[:q]
          end
        end
      RUBY
      "app/controllers/admin/posts_controller.rb" => <<~RUBY,
        module Admin
          class PostsController < ::PostsController
          end
        end
      RUBY
      "app/views/posts/index.html.erb" => "<%= raw @query %>\n"
    )
  end

  def test_templates_and_partials_found_in_parent_and_application_directories
    assert_equal ["app/views/application/_search.html.erb:1 Unescaped user input",
                  "app/views/posts/show.html.erb:1 Unescaped user input"], xss(
      "app/controllers/posts_controller.rb" => "class PostsController < ApplicationController\nend\n",
      "app/controllers/drafts_controller.rb" => <<~RUBY,
        class DraftsController < PostsController
          def show
            @title = params[:title]
          end

          def search
            render "search", query: params[:q]
          end
        end
      RUBY
      "app/views/posts/show.html.erb" => "<%= raw @title %>\n",
      "app/views/drafts/search.html.erb" => "<%= render \"search\", query: params[:q] %>\n",
      "app/views/application/_search.html.erb" => "<%= raw query %>\n"
    )
  end

  def test_dynamic_layouts
    assert_equal ["app/views/layouts/admin.html.erb:1 Unescaped user input",
                  "app/views/layouts/print.html.erb:1 Unescaped user input"], xss(
      "app/controllers/reports_controller.rb" => <<~RUBY,
        class ReportsController < ApplicationController
          layout :choose_layout
          before_action :set_title

          def index; end

          private

          def set_title
            @title = params[:title]
          end

          def choose_layout
            params[:print] ? "print" : "admin"
          end
        end
      RUBY
      "app/controllers/pages_controller.rb" => <<~RUBY,
        class PagesController < ApplicationController
          layout -> { "marketing" }
          def index; end
        end
      RUBY
      "app/views/layouts/admin.html.erb" => "<%= raw @title %>\n",
      "app/views/layouts/print.html.erb" => "<%= raw @title %>\n",
      "app/views/layouts/marketing.html.erb" => "<%= raw @title %>\n",
      "app/views/layouts/application.html.erb" => "<%= raw @title %>\n"
    )
  end

  def test_layout_symbols_name_methods
    assert_equal [], xss(
      "app/controllers/reports_controller.rb" => <<~RUBY,
        class ReportsController < ApplicationController
          layout :admin
          def index
            @title = params[:title]
          end

          private

          def admin = false
        end
      RUBY
      "app/views/layouts/admin.html.erb" => "<%= raw @title %>\n"
    )
  end

  def test_local_assigns
    assert_equal ["app/views/posts/_row.html.erb:1 Unescaped user input",
                  "app/views/posts/_row.html.erb:2 Unescaped user input",
                  "app/views/posts/_row.html.erb:4 Unescaped user input"], xss(
      "app/controllers/posts_controller.rb" => "class PostsController < ApplicationController\n  def index; end\nend\n",
      "app/views/posts/index.html.erb" => "<%= render \"row\", title: params[:title] %>\n<%= render \"row\" %>\n",
      "app/views/posts/_row.html.erb" => <<~ERB
        <%= raw local_assigns[:title] %>
        <%= raw local_assigns.fetch(:title, "") %>
        <%= raw local_assigns[:subtitle] %>
        <%= raw local_assigns.fetch(:subtitle, params[:subtitle]) %>
      ERB
    )
  end

  def test_view_components
    assert_equal ["app/components/alert_component.html.erb:1 Unescaped user input",
                  "app/components/alert_component.html.erb:2 Unescaped user input",
                  "app/components/alert_component.html.erb:3 Unescaped user input",
                  "app/components/card_component/card_component.html.erb:1 Unescaped user input"], xss(
      "app/components/alert_component.rb" => <<~RUBY,
        class AlertComponent < ViewComponent::Base
          attr_reader :kind

          def initialize(message:, kind:, icon: "info")
            @message = message
            @kind = kind
            @icon = icon
          end

          def heading
            "Alert: \#{@message}"
          end
        end
      RUBY
      "app/components/alert_component.html.erb" => <<~ERB,
        <%= raw @message %>
        <%= raw kind %>
        <%= raw heading %>
        <%= raw @icon %>
      ERB
      "app/components/card_component.rb" => <<~RUBY,
        class CardComponent < ViewComponent::Base
          def initialize(title)
            @title = title
          end
        end
      RUBY
      "app/components/card_component/card_component.html.erb" => "<%= raw @title %>\n",
      "app/controllers/alerts_controller.rb" => <<~RUBY,
        class AlertsController < ApplicationController
          def show
            render AlertComponent.new(message: params[:message], kind: params[:kind])
            render CardComponent.new(params[:title])
          end
        end
      RUBY
    )
  end
  def test_implicit_actions_render_templates_with_callback_variables
    assert_equal ["app/views/widgets/show.html.erb:1 Unescaped user input"], xss(
      "app/controllers/widgets_controller.rb" => <<~RUBY,
        class WidgetsController < ActionController::Base
          before_action :set_token

          private

          def set_token
            @token = params[:token]
          end
        end
      RUBY
      "app/views/widgets/show.html.erb" => "<%= raw @token %>\n"
    )
  end

  def test_templates_of_gem_parent_controllers
    assert_equal ["app/views/devise/sessions/new.html.erb:1 Unescaped user input",
                  "app/views/fields/secret_field/_show.html.erb:1 Unescaped user input",
                  "app/views/super_admin/application/_navigation.html.erb:1 Unescaped user input"], xss(
      "app/controllers/users/sessions_controller.rb" => <<~RUBY,
        class Users::SessionsController < Devise::SessionsController
          before_action { @hint = params[:hint] }
        end
      RUBY
      "app/controllers/super_admin/application_controller.rb" => <<~RUBY,
        class SuperAdmin::ApplicationController < Administrate::ApplicationController
          before_action { @banner = params[:banner] }
        end
      RUBY
      "app/views/devise/sessions/new.html.erb" => "<%= raw @hint %>\n",
      "app/views/super_admin/application/_navigation.html.erb" => "<%= raw @banner %>\n",
      "app/views/fields/secret_field/_show.html.erb" => "<%= raw @banner %>\n"
    )
  end

  def test_extra_view_roots_of_mailers
    assert_equal ["app/views/mailers/export_mailer/completed.html.erb:1 Unescaped user input"], xss(
      "app/mailers/application_mailer.rb" => <<~RUBY,
        class ApplicationMailer < ActionMailer::Base
          append_view_path Rails.root.join("app/views/mailers")
        end
      RUBY
      "app/mailers/export_mailer.rb" => <<~RUBY,
        class ExportMailer < ApplicationMailer
          def completed(name)
            @name = name
          end
        end
      RUBY
      "app/controllers/exports_controller.rb" => <<~RUBY,
        class ExportsController < ApplicationController
          def create
            ExportMailer.completed(params[:name]).deliver_later
          end
        end
      RUBY
      "app/views/mailers/export_mailer/completed.html.erb" => "<%= raw @name %>\n"
    )
  end

  def test_interpolated_partial_names
    assert_equal ["app/views/events/event/eventable/_comment.html.erb:1 Unescaped user input",
                  "app/views/notifications/mention/_body.html.erb:1 Unescaped user input"], xss(
      "app/controllers/events_controller.rb" => <<~RUBY,
        class EventsController < ApplicationController
          def index; end
        end
      RUBY
      "app/views/events/index.html.erb" => <<~'ERB',
        <%= render "events/event/eventable/#{@event.action}", note: params[:note] %>
        <%= render "notifications/#{@kind}/body", note: params[:note] %>
      ERB
      "app/views/events/event/eventable/_comment.html.erb" => "<%= raw note %>\n",
      "app/views/notifications/mention/_body.html.erb" => "<%= raw note %>\n"
    )
  end

  def test_turbo_stream_partials_and_templates
    assert_equal ["app/views/filters/_toggle.html.erb:1 Unescaped user input",
                  "app/views/filters/show.html+phone.erb:1 Unescaped user input"], xss(
      "app/controllers/filters_controller.rb" => <<~RUBY,
        class FiltersController < ApplicationController
          def show
            @name = params[:name]
          end
        end
      RUBY
      "app/views/filters/show.html+phone.erb" => "<%= raw @name %>\n",
      "app/views/filters/show.turbo_stream.erb" => <<~ERB,
        <%= turbo_stream.replace("toggle", partial: "filters/toggle", locals: { name: params[:name] }) %>
      ERB
      "app/views/filters/_toggle.html.erb" => "<%= raw name %>\n"
    )
  end

  def test_custom_partial_paths_of_records
    assert_equal ["app/views/cards/comments/_comment.html.erb:1 Unescaped user input"], xss(
      "app/models/comment.rb" => <<~'RUBY',
        class Comment < ApplicationRecord
          def to_partial_path
            "cards/#{super}"
          end
        end
      RUBY
      "app/controllers/comments_controller.rb" => <<~RUBY,
        class CommentsController < ApplicationController
          def show
            @note = params[:note]
          end
        end
      RUBY
      "app/views/comments/show.html.erb" => "<%= render @comment %>\n",
      "app/views/cards/comments/_comment.html.erb" => "<%= raw @note %>\n"
    )
  end

  def test_public_activity_partials
    assert_equal ["app/views/public_activity/comment/_create.html.erb:1 Unescaped user input"], xss(
      "app/controllers/activities_controller.rb" => <<~RUBY,
        class ActivitiesController < ApplicationController
          def index
            @title = params[:title]
          end
        end
      RUBY
      "app/views/activities/index.html.erb" => "<%= render_activities(@activities) %>\n",
      "app/views/public_activity/comment/_create.html.erb" => "<%= raw @title %>\n"
    )
  end
  def test_devise_and_kaminari_views
    assert_equal ["app/views/devise/sessions/new.html.erb:1 Unescaped user input",
                  "app/views/kaminari/notices/_page.html.erb:1 Unescaped user input"], xss(
      "app/controllers/application_controller.rb" => <<~RUBY,
        class ApplicationController < ActionController::Base
          before_action { @banner = params[:banner] }
        end
      RUBY
      "app/controllers/notices_controller.rb" => "class NoticesController < ApplicationController\n  def index; end\nend\n",
      "app/views/notices/index.html.erb" => "<%= paginate @notices, theme: :notices %>\n",
      "app/views/kaminari/notices/_page.html.erb" => "<%= raw @banner %>\n",
      "app/views/kaminari/_page.html.erb" => "<%= raw @banner %>\n",
      "app/views/devise/sessions/new.html.erb" => "<%= raw @banner %>\n"
    )
  end
  def test_nested_layouts_layout_options_and_mail_template_paths
    assert_equal ["app/views/comment_mailer/invoice/notification.html.erb:1 Unescaped user input",
                  "app/views/layouts/bare.html.erb:1 Unescaped user input",
                  "app/views/layouts/mailer/base.html.erb:1 Unescaped user input"], xss(
      "app/mailers/application_mailer.rb" => <<~RUBY,
        class ApplicationMailer < ActionMailer::Base
          layout "mailer/default"
        end
      RUBY
      "app/mailers/comment_mailer.rb" => <<~'RUBY',
        class CommentMailer < ApplicationMailer
          def notification(note)
            @note = note
            settings = { subject: "New", template_path: "comment_mailer/#{@note.class.name.underscore}" }
            mail(settings.merge(headers))
          end
        end
      RUBY
      "app/controllers/comments_controller.rb" => <<~RUBY,
        class CommentsController < ApplicationController
          def create
            CommentMailer.notification(params[:note]).deliver_later
          end

          def wrapped
            @title = params[:title]
            render layout: "bare"
          end
        end
      RUBY
      "app/views/layouts/mailer/default.html.erb" => "<%= render template: \"layouts/mailer/base\" %>\n",
      "app/views/layouts/mailer/base.html.erb" => "<%= raw @note %>\n",
      "app/views/comment_mailer/invoice/notification.html.erb" => "<%= raw @note %>\n",
      "app/views/layouts/bare.html.erb" => "<%= raw @title %>\n"
    )
  end
end

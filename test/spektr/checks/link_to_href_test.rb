require "test_helper"

class LinkToHrefTest < Minitest::Test
  def test_it_fails_with_a_user_supplied_value_with_block
    code = <<-CODE
      <%=
      link_to params[:blog] do
        "hello"
      end
      %>
    CODE
    app = Spektr::App.new(checks: [Spektr::Checks::LinkToHref])
    view = Spektr::Targets::View.new("index.html.erb", code)
    check = Spektr::Checks::LinkToHref.new(app, view)
    check.run
    assert_equal 1, app.warnings.size
  end

  def test_it_fails_with_a_user_supplied_value
    code = <<-CODE
      <%= link_to "Hello", params[:blog] %>
      <%= link_to "Hello".html_safe, params[:blog] %>
      link_to "\#{inline_svg_tag('email.svg', aria_hidden: true, class: 'crayons-icon', title: 'email')}Sign up with Email".html_safe,
                request.params.merge(state: "email_signup").except("i"),
                class: "crayons-btn crayons-btn--l crayons-btn--brand-email crayons-btn--icon-left whitespace-nowrap",
                data: { no_instant: "" }
    CODE
    app = Spektr::App.new(checks: [Spektr::Checks::LinkToHref])
    view = Spektr::Targets::View.new("index.html.erb", code)
    check = Spektr::Checks::LinkToHref.new(app, view)
    check.run
    assert_equal 2, app.warnings.size
  end

  def test_it_does_not_crash_when_action_body_has_a_conditional
    controller_code = <<-CODE
      class PostsController < ApplicationController
        def show
          if params[:id]
            @url = params[:id]
          end
        end
      end
    CODE
    controller = Spektr::Targets::Controller.new("posts_controller.rb", controller_code)

    view_code = <<-CODE
      <%= link_to "Hello", @url %>
    CODE
    app = Spektr::App.new(checks: [Spektr::Checks::LinkToHref])
    app.controllers = [controller]
    view = Spektr::Targets::View.new("app/views/posts/show.html.erb", view_code)
    check = Spektr::Checks::LinkToHref.new(app, view)
    check.run
  end

  def test_it_does_not_crash_with_double_splat_hash_argument
    code = <<-CODE
      <%= link_to notification_path_for(recipient: recipient, **nav_params), data: data do %>
        Hello
      <% end %>
    CODE
    app = Spektr::App.new(checks: [Spektr::Checks::LinkToHref])
    view = Spektr::Targets::View.new("index.html.erb", code)
    check = Spektr::Checks::LinkToHref.new(app, view)
    check.run
  end

  def test_it_does_not_ship_a_debugger_require
    offenders = Dir[File.expand_path("../../../../lib/**/*.rb", __FILE__)].select do |file|
      File.read(file) =~ /^\s*require ["'](byebug|debug|pry)["']/
    end
    assert_empty offenders, "a debugger require in lib/ breaks every scan"
  end

  def test_it_does_not_fail_with_url_helpers_in_the_block_form
    code = <<-CODE
      <%= link_to school_activities_path(params[:id]) do %>
        Hello
      <% end %>
    CODE
    app = Spektr::App.new(checks: [Spektr::Checks::LinkToHref])
    view = Spektr::Targets::View.new("index.html.erb", code)
    check = Spektr::Checks::LinkToHref.new(app, view)
    check.run
    assert_equal 0, app.warnings.size
  end

  def test_it_does_not_fail_with_url_helpers
    code = <<-CODE
      <%= link_to school.activities.count, school_activities_path(params[:id]) %>
      <%= link_to school.activities.count, school_activities_path(params[:id]) %>
    CODE
    app = Spektr::App.new(checks: [Spektr::Checks::LinkToHref])
    view = Spektr::Targets::View.new("index.html.erb", code)
    check = Spektr::Checks::LinkToHref.new(app, view)
    check.run
    assert_equal 0, app.warnings.size
  end

  def test_records_are_turned_into_routes
    view = <<~'ERB'
      <%= link_to @post.title, @post %>
      <%= link_to "Author", @post.author %>
      <%= link_to "Cover", url_for(@post.cover_image) %>
      <%= link_to "Edit", [:admin, @post] %>
      <% @post.comments.each do |comment| %><%= link_to "Comment", comment %><% end %>
      <%= link_to "Other", Post.find(params[:other_id]) %>
      <%= link_to "Typed", params[:type].constantize.find(params[:id]) %>
      <%= link_to @event do %>Event<% end %>
      <%= link_to "Typed", TYPES[params[:type]].find(params[:id]) %>
      <%= render "posts/row", post: @post %>
    ERB
    assert_equal [], warnings(view, { "app/views/posts/_row.html.erb" => "<%= link_to post.title, post %>\n" })
  end

  def test_user_controlled_urls_are_still_reported
    # line 1 is reported as a model attribute, the others as user input
    view = <<~'ERB'
      <%= link_to "Website", @post.website %>
      <%= link_to "Back", params[:return_to] %>
      <%= link_to "Post", @post_url %>
      <%= link_to "Fake", @comment %>
      <%= link_to "Search", "#{params[:scheme]}://example.com" %>
      <%= link_to "Hash", params.to_unsafe_h.merge(format: :csv) %>
      <%= link_to "First", params[:urls].first %>
      <%= link_to "Found", params[:urls].find { |url| url.start_with?("j") } %>
    ERB
    assert_equal [1, 2, 3, 4, 5, 6, 7, 8], warnings(view)
  end

  def test_model_attributes_are_reported
    view = <<~'ERB'
      <%= link_to "Website", @post.website %>
      <% @post.comments.each do |comment| %><%= link_to comment.author_name, comment.homepage %><% end %>
      <%= link_to "Cover", @post.cover_image.url %>
      <%= link_to "Profile", "/users/#{@post.author_id}" %>
      <%= link_to "Post", @post %>
      <%= link_to "Stripe", @post.stripe_dashboard_url %>
      <%= link_to "Pay", @post.payment_url %>
      <%= link_to "Audit", @post.audit_url %>
      <%= link_to "Dashboard", @post.any_dashboard_url %>
      <% @post.comments.each do |comment| %><%= link_to "View", comment %><% end %>
      <%= link_to "Linked", @post.linked_object %>
    ERB
    assert_equal [
      [1, "Cross-Site Scripting: Unsafe model attribute in link_to", :medium],
      [2, "Cross-Site Scripting: Unsafe model attribute in link_to", :medium]
    ], warnings(view, details: true)
  end

  def test_records_passed_to_mailers_are_not_attributes
    app = Spektr::App.new(checks: [Spektr::Checks::LinkToHref])
    app.models << Spektr::Targets::Model.new("app/models/report.rb", <<~RUBY)
      class Report < ApplicationRecord
        after_create { ReportMailer.with(report: self).created.deliver_later }
      end
    RUBY
    app.app_files << Spektr::Targets::Base.new("app/mailers/report_mailer.rb", <<~RUBY)
      class ReportMailer < ApplicationMailer
        def created
          @report = params[:report]
        end
      end
    RUBY
    app.views << Spektr::Targets::View.new("app/views/report_mailer/created.html.erb", <<~ERB)
      <%= link_to "View", @report %>
      <%= link_to "Source", @report.source_url %>
    ERB
    app.scan!
    assert_equal [2], app.warnings.map { |warning| warning.location.start_line }
  end

  def test_strings_with_a_fixed_scheme_are_safe
    view = <<~'ERB'
      <%= link_to "Filter", "?filter=#{params[:filter]}" %>
      <%= link_to "Path", "/search/#{params[:q]}" %>
      <%= link_to "Site", "https://example.com/#{params[:path]}" %>
      <%= link_to "Mail", "mailto:#{params[:email]}" %>
      <%= link_to "Plus", "/search/" + params[:q] %>
      <%= link_to "Comment", "#{post_url(@post)}#comment-#{params[:id]}" %>
      <%= link_to "Other", "#{params[:host]}/posts" %>
    ERB
    assert_equal [7], warnings(view)
  end

  private

  def warnings(view, partials = {}, details: false)
    app = Spektr::App.new(checks: [Spektr::Checks::LinkToHref])
    app.models << Spektr::Targets::Model.new("app/models/post.rb", <<~RUBY)
      class Post < ApplicationRecord
        belongs_to :author
        belongs_to :event
        has_many :comments
        has_one_attached :cover_image

        def stripe_dashboard_url
          "https://dashboard.stripe.com/posts/\#{stripe_id}"
        end

        def payment_url
          return if payment_id.nil?

          url = "https://payments.example.com"
          url += "/\#{payment_id}"
          url
        end

        def any_dashboard_url
          author.try(:dashboard_url) || stripe_dashboard_url
        end

        define_method(:audit_url) { "https://audit.example.com/\#{id}" }

        def linked_object
          return author.profile if author

          self.event || first_comment
        end

        def first_comment
          comments.first
        end
      end
    RUBY
    app.models << Spektr::Targets::Model.new("app/models/event.rb", "class Event < ApplicationRecord; end")
    app.models << Spektr::Targets::Model.new("app/models/author.rb", <<~'RUBY')
      class Author < ApplicationRecord
        has_one :profile

        def dashboard_url
          "https://example.com/authors/#{id}"
        end
      end
    RUBY
    app.controllers << Spektr::Targets::Controller.new("app/controllers/posts_controller.rb", <<~RUBY)
      class PostsController < ApplicationController
        def show
          @post = Post.find(params[:id])
          @event = Event.find_by(slug: params[:slug])
          @post_url = params[:url]
          @comment = params[:comment]
        end
      end
    RUBY
    app.views << Spektr::Targets::View.new("app/views/posts/show.html.erb", view)
    partials.each { |path, code| app.views << Spektr::Targets::View.new(path, code) }
    app.scan!
    return app.warnings.map { |warning| [warning.location.start_line, warning.message, warning.confidence] }.sort if details

    app.warnings.map { |warning| warning.location.start_line }.sort
  end
end

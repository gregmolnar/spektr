require "test_helper"

class JsonEncodingTest < Minitest::Test
  def test_it_reports_json_encoding_in_affected_versions
    app = Spektr::App.new(checks: [Spektr::Checks::JsonEncoding])
    app.rails_version = Gem::Version.new("4.1.5")
    controller = Spektr::Targets::Controller.new("posts_controller.rb", <<~RUBY)
      class PostsController
        def index
          render json: Post.all.to_json
        end
      end
    RUBY
    Spektr::Checks::JsonEncoding.new(app, controller).run
    assert_equal [3], app.warnings.map { |warning| warning.location.start_line }
  end

  def test_it_does_not_report_fixed_versions
    app = Spektr::App.new(checks: [Spektr::Checks::JsonEncoding])
    app.rails_version = Gem::Version.new("4.2.5")
    controller = Spektr::Targets::Controller.new("posts_controller.rb", "Post.all.to_json")
    Spektr::Checks::JsonEncoding.new(app, controller).run
    assert_empty app.warnings
  end
end

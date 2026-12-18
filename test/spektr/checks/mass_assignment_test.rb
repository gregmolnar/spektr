require "test_helper"

class MassAssignmentTest < Minitest::Test
  def setup
    model = <<-CODE
      class Post
      end
    CODE
    @app = Spektr::App.new(checks: [Spektr::Checks::MassAssignment])
    model = Spektr::Targets::Model.new("post.rb", model)
    @app.models << model
  end

  def test_it_fails_with_params_assignment
    code = <<-CODE
      class BlogController
        def create
          post = Post.new(params[:post])
        end
      end
    CODE
    controller = Spektr::Targets::Controller.new("blog_controller.rb", code)
    check = Spektr::Checks::MassAssignment.new(@app, controller)
    check.run
    assert_equal 1, @app.warnings.size
  end

  def test_it_doesnt_fail_with_permit
    code = <<-CODE
      class BlogController
        def create
          post = Post.new(params[:post].permit(:title, :body))
        end

        def update
          update_params = params[:post].permit(:title, :body)
          post = Post.new(update_params)
        end
      end
    CODE
    controller = Spektr::Targets::Controller.new("blog_controller.rb", code)
    check = Spektr::Checks::MassAssignment.new(@app, controller)
    check.run
    assert_equal 0, @app.warnings.size
  end

  def test_it_fails_with_permit_bang
    code = <<-CODE
      class BlogController
        def create
          post = Post.new(params[:post].permit!)
        end
      end
    CODE
    controller = Spektr::Targets::Controller.new("blog_controller.rb", code)
    check = Spektr::Checks::MassAssignment.new(@app, controller)
    check.run
    assert_equal 1, @app.warnings.size
  end

  def test_unpermitted_params_through_variables_helpers_and_splats
    code = <<~CODE
      class BlogController
        def create
          attributes = params.require(:post)
          Post.new(attributes)
          Post.create(raw_params.except(:id))
          Post.new(**params[:post], user: current_user)
        end

        private

        def raw_params
          params[:post]
        end
      end
    CODE
    assert_equal [4, 5, 6], warning_lines(code)
  end

  def test_explicit_attributes_and_non_params_arguments_are_fine
    code = <<~CODE
      class BlogController
        def create
          Post.new(title: params[:title], user: current_user)
          Post.new({ title: params[:title] })
          Post.new(request.user_agent)
          Post.create(post_params.merge(user: current_user))
          Post.new(params.expect(post: [:title]))
        end

        private

        def post_params
          params.require(:post).permit(:title, :body)
        end
      end
    CODE
    assert_equal [], warning_lines(code)
  end

  private

  def warning_lines(code)
    controller = Spektr::Targets::Controller.new("blog_controller.rb", code)
    Spektr::Checks::MassAssignment.new(@app, controller).run
    @app.warnings.map { |warning| warning.location.start_line }.sort
  end
end

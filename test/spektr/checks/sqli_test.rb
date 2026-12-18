require "test_helper"

class SqliTest < Minitest::Test
  def setup
    @app = Spektr::App.new(checks: [Spektr::Checks::Sqli])
  end

  def test_it_fails_with_dangerous_methods_and_user_input
    code = <<-CODE
      class BlogController
        def index
          Post.count(:id)
          Post.average(params[:column])
          Post.count(params[:column])
          Post.maximum(params[:column])
          Post.minimum(params[:column])
          Post.sum(params[:column])

          Post.calculate(:sum, :total)
          Post.calculate(:sum, params[:cookie])

          Post.delete_by(id: 1)
          Post.delete_by(params[:key] => 1)
          Post.delete_by(id: params[:key])
          Post.delete_by("id=\#{params[:id]}")

          Post.exists?(1)
          Post.exists?(params[:id])

          Post.find_by(params[:id])
          Post.find_by!(params[:id])
          Post.find_or_create_by(params[:id])
          Post.find_or_create_by!(params[:id])
          Post.find_or_initialize_by(params[:id])

          Post.from(params[:from])
          Post.group(params[:group])
          Post.having(params[:having])
          Post.joins(params[:join])
          Post.lock(params[:lock])

          Post.where(params[:q])
          Post.where("id = \#{params[:q]}")
          Post.where.not(params[:q])
          Post.rewhere(params[:q])

          Post.select(params[:field])
          Post.reselect(params[:field])

          Post.update_all(params[:q])
          term = params[:term]
          Product.find_by_sql("SELECT * FROM products WHERE title LIKE '%\#{term}%'")
          Post.where(foo: params[:bar])
        end
      end
    CODE
    controller = Spektr::Targets::Controller.new("blog_controller.rb", code)
    check = Spektr::Checks::Sqli.new(@app, controller)
    check.run
    # delete_by(id: params[:key]) is safe: hash values are bound
    assert_equal 27, @app.warnings.size
  end

  def test_conditions_rails_quotes_or_binds_are_safe
    code = <<~CODE
      class BlogController
        def index
          Post.where(title: params[:title])
          Post.where("title = ?", params[:title])
          Post.where(["title = ?", params[:title]])
          Post.exists?(["title = ?", params[:title]])
          Post.find_by(post_params)
          Post.where(params.require(:post).permit!)
          conditions = { title: params[:title] }
          Post.where(conditions)
          Post.where(filters)
        end

        private

        def post_params
          params.require(:post).permit(:title)
        end

        def filters
          { title: params[:title], author: params[:author] }
        end
      end
    CODE
    assert_equal [], warning_lines(code)
  end

  def test_user_controlled_sql_fragments_are_reported
    code = <<~CODE
      class BlogController
        def index
          Post.where(params[:column] => 1)
          Post.where(["title = \#{params[:title]}"])
          Post.order(params[:order]).select([params[:field]])
          Post.where(conditions)
        end

        private

        def conditions
          "title = '\#{params[:title]}'"
        end
      end
    CODE
    assert_equal [3, 4, 5, 6], warning_lines(code)
  end

  private

  def warning_lines(code)
    app = Spektr::App.new(checks: [Spektr::Checks::Sqli])
    controller = Spektr::Targets::Controller.new("blog_controller.rb", code)
    Spektr::Checks::Sqli.new(app, controller).run
    app.warnings.map { |warning| warning.location.start_line }.sort
  end
end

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
    # line 5 has two sinks: order and select
    assert_equal [3, 4, 5, 5, 6], warning_lines(code)
  end

  def test_raw_sql_on_connections
    code = <<~'CODE'
      class ReportsController
        def index
          ActiveRecord::Base.connection.execute("SELECT * FROM posts WHERE id = #{params[:id]}")
          Post.lease_connection.select_all("SELECT * FROM posts ORDER BY #{params[:sort]}")
          conn = ActiveRecord::Base.connection
          conn.select_value("SELECT count(*) FROM #{params[:table]}")
          ActiveRecord::Base.with_connection { |c| c.exec_query("DELETE FROM #{params[:table]}") }
          Post.connection.raw_connection.exec("SELECT #{params[:column]}")
          Post.count_by_sql("SELECT count(*) FROM posts WHERE #{params[:q]}")
          Arel.sql(params[:sql])
          Post.where(Arel.sql("title = '#{params[:title]}'"))
        end
      end
    CODE
    assert_equal [3, 4, 6, 7, 8, 9, 10, 11], warning_lines(code)
  end

  def test_sanitized_and_unrelated_calls_are_safe
    code = <<~'CODE'
      class ReportsController
        def index
          ActiveRecord::Base.connection.execute("SELECT * FROM posts WHERE id = #{ActiveRecord::Base.connection.quote(params[:id])}")
          Post.connection.select_all(Post.sanitize_sql_array(["SELECT * FROM posts WHERE id = ?", params[:id]]))
          Post.where("title = #{sanitize_sql(params[:title])}")
          Post.connection.select_all(["SELECT * FROM posts WHERE id = ?", params[:id]])
          Importer.execute(params[:file])
          @post.update(params[:post])
          Post.where("title LIKE #{sanitize_sql_like(params[:q])}")
          Post.connection.execute("SELECT * FROM posts #{search_condition}")
        end

        private

        def search_condition
          query = sanitize_sql_like(params[:q])
          Post.sanitize_sql_array(["WHERE title ILIKE :q", { q: "%#{query}%" }])
        end
      end
    CODE
    assert_equal [9], warning_lines(code)
  end

  def test_order_and_pluck_depend_on_the_rails_version
    code = <<~'CODE'
      class PostsController
        def index
          Post.order(params[:sort])
          Post.reorder("#{params[:column]} DESC")
          Post.pluck(params[:column])
          Post.order(params[:sort] => :desc)
          Post.order(:created_at)
          Post.order(Arel.sql(params[:sort]))
        end
      end
    CODE
    assert_equal [[3, :high], [4, :high], [5, :high], [8, :high]], warnings(code, rails: "5.2.0")
    assert_equal [[8, :high]], warnings(code, rails: "7.1.0")
    assert_equal [[3, :medium], [4, :medium], [5, :medium], [8, :high]], warnings(code, rails: nil)
  end

  private

  def warnings(code, rails:)
    app = Spektr::App.new(checks: [Spektr::Checks::Sqli])
    app.define_singleton_method(:rails_version) { rails && Gem::Version.new(rails) }
    controller = Spektr::Targets::Controller.new("posts_controller.rb", code)
    Spektr::Checks::Sqli.new(app, controller).run
    app.warnings.map { |warning| [warning.location.start_line, warning.confidence] }.sort
  end

  def warning_lines(code)
    app = Spektr::App.new(checks: [Spektr::Checks::Sqli])
    controller = Spektr::Targets::Controller.new("blog_controller.rb", code)
    Spektr::Checks::Sqli.new(app, controller).run
    app.warnings.map { |warning| warning.location.start_line }.sort
  end
end

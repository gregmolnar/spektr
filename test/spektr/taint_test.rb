require "test_helper"

class TaintTest < Minitest::Test
  # Runs the eval check over the given controller (and optional lib files) and
  # returns the lines of the reported evals.
  def flagged_lines(controller_code, lib: {})
    app = Spektr::App.new(checks: [Spektr::Checks::Evaluation])
    app.controllers << Spektr::Targets::Controller.new("app/controllers/things_controller.rb", controller_code)
    lib.each { |path, code| app.lib_files << Spektr::Targets::Base.new(path, code) }
    app.scan!
    app.warnings.map { |warning| warning.location.start_line }.sort
  end

  def controller(body)
    "class ThingsController < ApplicationController\n#{body}\nend\n"
  end

  def test_both_sides_of_boolean_operators_are_followed
    assert_equal [3, 4], flagged_lines(controller(<<~RUBY))
      def index
        eval(default_code || params[:code])
        eval(params[:a] && params[:code])
      end
    RUBY
  end

  def test_mapping_blocks_give_the_block_values
    assert_equal [3, 4, 5, 9], flagged_lines(controller(<<~RUBY))
      def index
        eval(params[:codes].map { |code| code.strip }.join)
        eval(params[:codes].map(&:strip).join)
        eval(params[:codes].select { |code| code.present? }.join)
        eval(params[:codes].map { |code| code.to_i }.join)
        eval(params[:codes].map { "ls" }.join)
        eval(params[:codes].sum { |code| code.size }.to_s)
        eval(params[:codes].each_with_object([]) { |code, all| all << code }.join)
      end
    RUBY
  end

  def test_the_value_of_parentheses_is_the_last_statement
    assert_equal [3], flagged_lines(controller(<<~RUBY))
      def index
        eval((log("x"); params[:code]))
        eval((params[:code]; "ls"))
      end
    RUBY
  end

  def test_ternaries_and_case_branches_are_followed
    assert_equal [3, 4], flagged_lines(controller(<<~RUBY))
      def index
        eval(admin ? params[:code] : "ls")
        eval(case mode when :a then "ls" else params[:code] end)
        eval(if admin then "ls" end)
      end
    RUBY
  end

  def test_local_variables_are_scoped_to_their_method
    assert_equal [], flagged_lines(controller(<<~RUBY))
      def create
        code = params[:code]
      end

      def index
        code = "ls"
        eval(code)
      end
    RUBY
  end

  def test_an_unconditional_reassignment_replaces_the_tainted_value
    assert_equal [7], flagged_lines(controller(<<~RUBY))
      def index
        code = params[:code]
        code = "ls"
        eval(code)
        code = params[:other]
        eval(code)
      end
    RUBY
  end

  def test_a_conditional_reassignment_keeps_the_tainted_value
    assert_equal [5, 9], flagged_lines(controller(<<~RUBY))
      def index
        code = params[:code]
        code = "ls" if default?
        eval(code)

        other = params[:code]
        items.each { other = "ls" }
        eval(other)
      end
    RUBY
  end

  def test_a_variable_reassigned_from_itself_is_followed
    assert_equal [5], flagged_lines(controller(<<~RUBY))
      def index
        code = params[:code]
        code = code.strip
        eval(code)
      end
    RUBY
  end

  def test_compound_and_multiple_assignment
    assert_equal [6, 7], flagged_lines(controller(<<~RUBY))
      def index
        code = "ls "
        code += params[:args]
        first, second = params[:code], "ls"
        eval(code)
        eval(first)
      end
    RUBY
  end

  def test_numeric_conversions_and_predicates_are_safe
    assert_equal [], flagged_lines(controller(<<~RUBY))
      def index
        eval(params[:id].to_i)
        eval(Integer(params[:id]))
        eval(params[:code].present?)
        eval(params[:code].size)
      end
    RUBY
  end

  def test_block_parameters_of_tainted_collections
    assert_equal [3, 4, 5], flagged_lines(controller(<<~RUBY))
      def index
        params[:snippets].each { |snippet| eval(snippet) }
        params[:snippets].each { eval(it) }
        params[:snippets].each_with_index { |(snippet, _), i| eval(snippet) }
        ["ls"].each { |snippet| eval(snippet) }
      end
    RUBY
  end

  def test_instance_variables_assigned_in_callbacks
    assert_equal [4], flagged_lines(controller(<<~RUBY))
      before_action :set_code
      def index
        eval(@code)
      end

      private

      def set_code
        @code = params[:code]
      end
    RUBY
  end

  def test_return_values_of_methods_in_the_same_file
    assert_equal [3, 4], flagged_lines(controller(<<~RUBY))
      def index
        eval(code)
        eval(memoized_code)
        eval(safe_code)
      end

      private

      def code
        return "ls" if params[:code].blank?
        params[:code]
      end

      def memoized_code
        @memoized_code ||= params[:code]
      end

      def safe_code
        "ls"
      end
    RUBY
  end

  def test_method_parameters_are_followed_to_their_call_sites
    lib = { "app/services/runner.rb" => <<~RUBY }
      class Runner
        def run(code)
          eval(code)
        end
      end
    RUBY
    app = run_app(controller(<<~RUBY), lib)
      def index
        Runner.new.run(params[:code])
      end
    RUBY
    assert_equal ["app/services/runner.rb:3"], app

    assert_equal [], run_app(controller(<<~RUBY), lib)
      def index
        Runner.new.run("ls")
      end
    RUBY
  end

  def test_constructor_arguments_flow_into_instance_variables
    lib = { "app/services/runner.rb" => <<~RUBY }
      class Runner
        def self.call(code:, mode: "safe")
          new(code).run
        end

        def initialize(code)
          @code = code
        end

        def run
          eval(@code)
        end
      end
    RUBY
    assert_equal ["app/services/runner.rb:11"], run_app(controller(<<~RUBY), lib)
      def index
        Runner.call(code: params[:code])
      end
    RUBY

    assert_equal [], run_app(controller(<<~RUBY), lib)
      def index
        Runner.call(code: "ls", mode: params[:mode])
      end
    RUBY
  end

  def test_parameters_named_params_are_not_user_input_by_themselves
    lib = { "app/services/runner.rb" => <<~RUBY }
      class Runner
        def call(params)
          eval(params[:code])
        end
      end
    RUBY
    assert_equal ["app/services/runner.rb:3"], run_app(controller(<<~RUBY), lib)
      def index
        Runner.new.call(params)
      end
    RUBY
  end

  def test_records_looked_up_with_user_input_are_not_user_input
    assert_equal [], flagged_lines(controller(<<~RUBY))
      def index
        @post = Post.find(params[:id])
        eval(@post.title)
        eval(Post.where(user_id: params[:user_id]).page(params[:page]).first.body)
        eval(Ahoy::Message.find_by(token: params[:token]).content)
        eval(post_path(params[:id]))
      end
    RUBY
  end

  def test_models_with_nested_classes_are_recognized
    app = Spektr::App.new(checks: [Spektr::Checks::Evaluation])
    app.models << Spektr::Targets::Model.new("app/models/invoice.rb", <<~RUBY)
      class Invoice < ApplicationRecord
        class NotPaid < StandardError; end
      end
    RUBY
    app.controllers << Spektr::Targets::Controller.new("app/controllers/things_controller.rb", controller(<<~RUBY))
      def index
        eval(Invoice.create!(title: params[:title]).number)
      end
    RUBY
    app.scan!
    assert_empty app.warnings
  end

  def test_arguments_flow_through_string_building_and_module_functions
    assert_equal [3, 4, 5, 6], flagged_lines(controller(<<~RUBY))
      def index
        eval("ls " + params[:dir])
        eval(CGI.unescape(params[:code]))
        eval(format("ls %s", params[:dir]))
        eval(["ls", params[:dir]].join(" "))
        eval(logger.info(params[:code]))
      end
    RUBY
  end

  def test_instance_variables_of_other_actions_are_not_visible
    assert_equal [], flagged_lines(controller(<<~RUBY))
      def create
        @code = params[:code]
      end

      def show
        @code = "ls"
        eval(@code)
      end
    RUBY
  end

  def test_app_classes_are_followed_into_their_methods
    lib = { "app/services/command.rb" => <<~RUBY }
      class Command
        def self.build(name)
          "ls"
        end

        def initialize(name)
          @name = name
        end

        def label
          "command"
        end

        def to_s
          @name
        end
      end
    RUBY
    assert_equal ["app/controllers/things_controller.rb:6", "app/controllers/things_controller.rb:7"], run_app(controller(<<~RUBY), lib)
      def index
        eval(Command.new(params[:name]).label)
        eval(Command.build(params[:name]))
        eval(Command.new(params[:name]))
        eval(Command.new(params[:name]).to_s)
        eval(Unknown.new(params[:name]).to_s)
      end
    RUBY
  end

  def test_recursive_methods_terminate
    assert_equal [3], flagged_lines(controller(<<~RUBY))
      def index
        eval(build(params[:code], 3))
      end

      def build(code, depth)
        depth.zero? ? code : build(code, depth - 1)
      end
    RUBY
  end

  def test_controller_instance_variables_reach_the_view
    app = Spektr::App.new(checks: [Spektr::Checks::Xss])
    app.controllers << Spektr::Targets::Controller.new("app/controllers/things_controller.rb", <<~RUBY)
      class ThingsController < ApplicationController
        def index
          title = params[:title]
          @title = title
          @safe = "hello"
        end
      end
    RUBY
    app.views << Spektr::Targets::View.new("app/views/things/index.html.erb", "<%= raw @title %>\n<%= raw @safe %>\n")
    app.scan!
    assert_equal 1, app.warnings.size
  end

  private

  def run_app(controller_code, lib)
    app = Spektr::App.new(checks: [Spektr::Checks::Evaluation])
    app.controllers << Spektr::Targets::Controller.new("app/controllers/things_controller.rb", controller_code)
    lib.each { |path, code| app.lib_files << Spektr::Targets::Base.new(path, code) }
    app.scan!
    app.warnings.map { |warning| "#{warning.path}:#{warning.location.start_line}" }.sort
  end
end

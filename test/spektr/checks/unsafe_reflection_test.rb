require "test_helper"

class UnsafeReflectionTest < Minitest::Test
  def warnings(code)
    app = Spektr::App.new(checks: [Spektr::Checks::UnsafeReflection])
    controller = Spektr::Targets::Controller.new("app/controllers/reports_controller.rb", code)
    app.controllers << controller
    app.scan!
    app.warnings.map { |warning| [warning.location.start_line, warning.confidence] }.sort
  end

  def test_user_input_choosing_classes_and_methods
    code = <<~'RUBY'
      class ReportsController < ApplicationController
        def show
          params[:type].constantize.new
          params[:type].safe_constantize
          Object.const_get(params[:type])
          ActiveSupport::Inflector.constantize(params[:type])
          "Reports::#{params[:type]}Report".constantize
          report.method(params[:format]).call
          Report.all.map(&params[:column].to_sym)
          klass = params[:klass]
          klass.constantize
        end
      end
    RUBY
    assert_equal [[3, :high], [4, :high], [5, :high], [6, :high], [7, :medium], [8, :high], [9, :high], [11, :high]], warnings(code)
  end

  def test_guards_after_the_call_or_without_exit_do_not_count
    code = <<~'RUBY'
      class ReportsController < ApplicationController
        def show
          params[:type].constantize
          return unless TYPES.key?(params[:type])
        end

        def logged
          logger.info("unknown") unless TYPES.key?(params[:type])
          params[:type].constantize
        end
      end
    RUBY
    assert_equal [[3, :high], [9, :high]], warnings(code)
  end

  def test_fixed_names_are_safe
    code = <<~'RUBY'
      class ReportsController < ApplicationController
        TYPES = { "daily" => DailyReport }.freeze

        def show
          "DailyReport".constantize
          TYPES.fetch(params[:type])
          Object.const_get(:DailyReport)
          report.method(:format).call
          Report.all.map(&:title)
          report.public_send(:title)
          REPORTS.fetch(params[:type]).constantize
          REPORTS[params[:type]].constantize
        end

        def guarded
          return unless TYPES.key?(params[:type])

          params[:type].constantize
        end

        def wrapped
          if params[:type].in?(%w[DailyReport WeeklyReport])
            params[:type].safe_constantize
          end
        end
      end
    RUBY
    assert_equal [], warnings(code)
  end
end

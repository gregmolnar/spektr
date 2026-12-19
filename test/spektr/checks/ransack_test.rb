require "test_helper"

class RansackTest < Minitest::Test
  def test_detects_overly_permissive_ransackable_attributes
    code = <<~RUBY
      class User < ApplicationRecord
        def self.ransackable_attributes(auth_object = nil)
          authorizable_ransackable_attributes
        end

        def self.ransackable_associations(auth_object = nil)
          authorizable_ransackable_associations
        end
      end
    RUBY

    app = Spektr::App.new(checks: [Spektr::Checks::Ransack])
    model = Spektr::Targets::Model.new("app/models/user.rb", code)
    Spektr::Checks::Ransack.new(app, model).run

    assert_equal [[2, :medium], [6, :medium]], app.warnings.map { |w| [w.location.start_line, w.confidence] }.sort
  end

  def test_ignores_explicit_or_filtered_ransackable_attributes
    code = <<~RUBY
      class User < ApplicationRecord
        def self.ransackable_attributes(auth_object = nil)
          %w[name email created_at]
        end

        def self.ransackable_associations(auth_object = nil)
          authorizable_ransackable_associations - %w[api_tokens]
        end
      end
    RUBY

    app = Spektr::App.new(checks: [Spektr::Checks::Ransack])
    model = Spektr::Targets::Model.new("app/models/user.rb", code)
    Spektr::Checks::Ransack.new(app, model).run

    assert_empty app.warnings
  end

  def test_detects_ransack_call_on_ransack_below_4
    code = <<~RUBY
      class UsersController < ApplicationController
        def index
          @q = User.ransack(params[:q])
        end
      end
    RUBY

    app = Spektr::App.new(checks: [Spektr::Checks::Ransack])
    app.gem_specs = [Bundler::LazySpecification.new("ransack", "3.2.1", "ruby")]
    controller = Spektr::Targets::Controller.new("app/controllers/users_controller.rb", code)
    Spektr::Checks::Ransack.new(app, controller).run
    assert_equal [[3, :medium]], app.warnings.map { |w| [w.location.start_line, w.confidence] }

    app_v4 = Spektr::App.new(checks: [Spektr::Checks::Ransack])
    app_v4.gem_specs = [Bundler::LazySpecification.new("ransack", "4.2.1", "ruby")]
    Spektr::Checks::Ransack.new(app_v4, controller).run
    assert_empty app_v4.warnings
  end
end

require "test_helper"
require_relative "check_helper"

class PermitAttributesTest < Minitest::Test
  include CheckHelper

  def test_dangerous_attributes
    code = <<~'RUBY'
      class UsersController < ApplicationController
        private

        def user_params
          params.require(:user).permit(:name, :email, :admin,
                                       :account_id, :role,
                                       :category_id, role_ids: [],
                                       memberships_attributes: [:team_id, :note])
        end

        def other_params
          params.expect(user: [:name, :is_admin])
        end
      end
    RUBY
    assert_equal [[5, :high], [6, :high], [6, :medium], [7, :high], [8, :medium], [12, :high]],
      controller_warnings(Spektr::Checks::PermitAttributes, code, path: "app/controllers/users_controller.rb")
  end

  def test_harmless_attributes_and_non_params_receivers
    code = <<~'RUBY'
      class UsersController < ApplicationController
        def user_params
          params.require(:user).permit(:name, :email, tags: [])
        end

        def filter
          policy.permit(:admin)
        end

        def filter_params
          params.permit(:team_id, :page)
        end
      end
    RUBY
    assert_equal [], controller_warnings(Spektr::Checks::PermitAttributes, code, path: "app/controllers/users_controller.rb")
  end
end

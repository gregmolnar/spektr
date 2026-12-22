require "test_helper"
require_relative "check_helper"

class GlobalIdTest < Minitest::Test
  include CheckHelper

  def test_detects_unsigned_locator_calls_with_user_input
    code = <<~RUBY
      class RecordsController < ApplicationController
        def show
          @record = GlobalID::Locator.locate(params[:gid])
          @records = GlobalID::Locator.locate_many(params[:gids])
          @other = ::GlobalID::Locator.locate(cookies[:last_record])
        end
      end
    RUBY

    assert_equal [[3, :high], [4, :high], [5, :high]],
                 controller_warnings(Spektr::Checks::GlobalId, code)
  end

  def test_lowers_confidence_when_only_option_is_specified
    code = <<~RUBY
      class RecordsController < ApplicationController
        def show
          @record = GlobalID::Locator.locate(params[:gid], only: [Post, Comment])
          @records = GlobalID::Locator.locate_many(params[:gids], only: Post)
          @found = GlobalID.find(params[:gid], only: Post)
        end
      end
    RUBY

    assert_equal [[3, :medium], [4, :medium], [5, :medium]],
                 controller_warnings(Spektr::Checks::GlobalId, code)
  end

  def test_detects_global_id_find_and_parse_chains
    code = <<~RUBY
      class RecordsController < ApplicationController
        def show
          @a = GlobalID.find(params[:gid])
          @b = GlobalID.parse(params[:gid]).find
          @c = GlobalID.parse(params[:gid])&.find
          @d = GlobalID.new(params[:gid]).find(only: Document)
          gid = GlobalID.parse(params[:gid])
          @e = gid.find
          @klass = gid.model_class
        end
      end
    RUBY

    assert_equal [[3, :high], [4, :high], [5, :high], [6, :medium], [8, :high], [9, :high]],
                 controller_warnings(Spektr::Checks::GlobalId, code)
  end

  def test_ignores_signed_global_ids_and_non_user_input
    code = <<~RUBY
      class RecordsController < ApplicationController
        def show
          @a = GlobalID::Locator.locate_signed(params[:sgid])
          @b = GlobalID::Locator.locate_many_signed(params[:sgids])
          @c = SignedGlobalID.find(params[:sgid])
          @d = SignedGlobalID.parse(params[:sgid]).find
          @e = GlobalID::Locator.locate(current_user.to_gid)
          @f = GlobalID.find("gid://app/User/1")
          @g = GlobalID.parse(current_user.to_gid.to_s).find
        end
      end
    RUBY

    assert_empty controller_warnings(Spektr::Checks::GlobalId, code)
  end

  def test_detects_in_non_controller_targets_like_channels
    code = <<~RUBY
      class LobbyChannel < ApplicationCable::Channel
        def subscribed
          @record = GlobalID::Locator.locate(params[:gid])
        end
      end
    RUBY

    app = Spektr::App.new(checks: [Spektr::Checks::GlobalId])
    app.app_files << Spektr::Targets::Base.new("app/channels/lobby_channel.rb", code)
    app.scan!

    assert_equal [[3, :high]], app.warnings.map { |w| [w.location.start_line, w.confidence] }
  end
end

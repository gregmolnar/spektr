require "test_helper"
require_relative "check_helper"

class UnscopedFindTest < Minitest::Test
  include CheckHelper

  def test_detects_unscoped_find_and_find_by_id
    code = <<~RUBY
      class DocumentsController < ApplicationController
        def show
          @doc = Document.find(params[:id])
          @doc2 = Document.find_by(id: params[:id])
          @doc3 = Document.find_by!(id: params[:id])
        end
      end
    RUBY

    assert_equal [[3, :low], [4, :low], [5, :low]],
                 controller_warnings(Spektr::Checks::UnscopedFind, code)
  end

  def test_ignores_scoped_finds_and_non_user_input
    code = <<~RUBY
      class DocumentsController < ApplicationController
        def show
          @doc = current_user.documents.find(params[:id])
          @doc2 = Document.where(account: current_account).find(params[:id])
          @doc3 = Document.find_by(id: params[:id], user: current_user)
          @doc4 = Document.find(1)
          Find.find(params[:dir]) { |p| p }
        end
      end
    RUBY

    assert_empty controller_warnings(Spektr::Checks::UnscopedFind, code)
  end

  def test_ignores_inline_authorize_calls
    code = <<~RUBY
      class DocumentsController < ApplicationController
        def show
          @doc = Document.find(params[:id])
          authorize @doc
        end

        def edit
          doc = Document.find(params[:id])
          authorize doc, :edit?
        end

        def update
          @doc = authorize Document.find(params[:id])
        end

        def destroy
          @doc = Document.find_by!(id: params[:id])
          authorize! :destroy, @doc
        end

        def preview
          @doc = Document.find_by(id: params[:id])
          authorize [:admin, @doc]
        end

        def export
          authorize Document
          @doc = Document.find(params[:id])
        end
      end
    RUBY

    assert_empty controller_warnings(Spektr::Checks::UnscopedFind, code)
  end

  def test_ignores_before_action_find_when_all_actions_authorize
    code = <<~RUBY
      class DocumentsController < ApplicationController
        before_action :set_document, only: %i[show edit update destroy]

        def index
          @documents = Document.all
        end

        def show
          authorize @document
        end

        def edit
          authorize @document
        end

        def update
          authorize @document
          @document.update(document_params)
        end

        def destroy
          authorize @document
          @document.destroy
        end

        private

        def set_document
          @document = Document.find(params[:id])
        end
      end
    RUBY

    assert_empty controller_warnings(Spektr::Checks::UnscopedFind, code)
  end

  def test_flags_before_action_find_when_any_action_misses_authorize
    code = <<~RUBY
      class DocumentsController < ApplicationController
        before_action :set_document, only: %i[show edit update]

        def show
          authorize @document
        end

        def edit
          authorize @document
        end

        def update
          @document.update(document_params)
        end

        private

        def set_document
          @document = Document.find(params[:id])
        end
      end
    RUBY

    assert_equal [[19, :low]],
                 controller_warnings(Spektr::Checks::UnscopedFind, code)
  end

  def test_ignores_before_action_that_authorizes_inline_or_via_second_callback
    code = <<~RUBY
      class DocumentsController < ApplicationController
        before_action :set_document, only: %i[show edit]
        before_action :authorize_document, only: %i[show edit]
        before_action :load_and_authorize_note, only: :destroy

        def show; end
        def edit; end
        def destroy; end

        private

        def set_document
          @document = Document.find(params[:id])
        end

        def authorize_document
          authorize @document
        end

        def load_and_authorize_note
          @note = Note.find(params[:note_id])
          authorize @note
        end
      end
    RUBY

    assert_empty controller_warnings(Spektr::Checks::UnscopedFind, code)
  end

  def test_before_action_except_and_skip_before_action
    code = <<~RUBY
      class DocumentsController < ApplicationController
        before_action :set_document, except: :index
        skip_before_action :set_document, only: :new

        def index; end
        def new; end

        def show
          authorize @document
        end

        private

        def set_document
          @document = Document.find(params[:id])
        end
      end
    RUBY

    assert_empty controller_warnings(Spektr::Checks::UnscopedFind, code)
  end

  def test_before_action_block_find_with_authorized_actions
    code = <<~RUBY
      class DocumentsController < ApplicationController
        before_action only: %i[show edit] do
          @document = Document.find(params[:id])
        end

        def show
          authorize @document
        end

        def edit
          authorize @document
        end
      end
    RUBY

    assert_empty controller_warnings(Spektr::Checks::UnscopedFind, code)
  end

  def test_memoized_helper_method_authorization
    authorized_code = <<~RUBY
      class DocumentsController < ApplicationController
        def show
          authorize document
        end

        def edit
          authorize document
        end

        private

        def document
          @document ||= Document.find(params[:id])
        end
      end
    RUBY

    assert_empty controller_warnings(Spektr::Checks::UnscopedFind, authorized_code)

    missing_auth_code = <<~RUBY
      class DocumentsController < ApplicationController
        def show
          authorize document
        end

        def edit
          render json: document
        end

        private

        def document
          @document ||= Document.find(params[:id])
        end
      end
    RUBY

    assert_equal [[13, :low]],
                 controller_warnings(Spektr::Checks::UnscopedFind, missing_auth_code)
  end

  def test_flags_when_authorizing_different_record_or_on_receiver_or_out_of_order
    code = <<~RUBY
      class DocumentsController < ApplicationController
        def show
          @project = Project.find(params[:project_id])
          @doc = Document.find(params[:id])
          authorize @project
        end

        def edit
          @doc = Document.find(params[:id])
          payment_gateway.authorize(@doc)
        end

        def update
          authorize @doc
          @doc = Document.find(params[:id])
        end
      end
    RUBY

    assert_equal [[4, :low], [9, :low], [15, :low]],
                 controller_warnings(Spektr::Checks::UnscopedFind, code)
  end

  def test_cancancan_authorize_resource_and_skip
    code = <<~RUBY
      class DocumentsController < ApplicationController
        load_and_authorize_resource
        skip_authorize_resource only: :public_show

        def show
          @doc = Document.find(params[:id])
        end

        def public_show
          @doc = Document.find(params[:id])
        end
      end
    RUBY

    assert_equal [[10, :low]],
                 controller_warnings(Spektr::Checks::UnscopedFind, code)
  end
end

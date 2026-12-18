require "test_helper"

class ValidationRegexTest < Minitest::Test
  def test_detects_caret_and_dollar_in_validates_format
    code = <<~RUBY
      class User < ApplicationRecord
        validates :username, format: { with: /^[a-z0-9_]+$/ }
        validates :website, format: { with: /^https:\\/\\//, multiline: true }
        validates :slug, format: /[a-z]+$/
        validates_format_of :email, with: /^.+@.+$/
        validates :code, format: { without: /^admin/ }
      end
    RUBY

    assert_equal [[2, :medium], [3, :medium], [4, :medium], [5, :medium], [6, :medium]], warnings_for(code)
  end

  def test_resolves_local_regex_constant
    code = <<~RUBY
      class User < ApplicationRecord
        USERNAME_REGEX = /^[a-z]+$/
        SAFE_REGEX = /\\A[a-z]+\\z/

        validates :username, format: { with: USERNAME_REGEX }
        validates :nickname, format: { with: SAFE_REGEX }
      end
    RUBY

    assert_equal [[5, :medium]], warnings_for(code)
  end

  def test_ignores_safe_anchors_escaped_chars_and_character_classes
    code = <<~RUBY
      class User < ApplicationRecord
        validates :username, format: { with: /\\A[a-z0-9_]+\\z/ }
        validates :name, format: { with: /\\A[^<>]+\\z/ }
        validates :price, format: { with: /\\A\\$\\d+\\.\\d{2}\\z/ }
        validates :tag, format: { with: /\\A[a-z$^]+\\z/ }
        validates :bio, format: {
          with: /
            \\A
            [a-z]+ # cannot use ^ or $ here
            \\z
          /x
        }
      end
    RUBY

    assert_empty warnings_for(code)
  end

  private

  def warnings_for(code)
    app = Spektr::App.new(checks: [Spektr::Checks::ValidationRegex])
    model = Spektr::Targets::Model.new("app/models/user.rb", code)
    Spektr::Checks::ValidationRegex.new(app, model).run
    app.warnings.map { |w| [w.location&.start_line, w.confidence] }.sort
  end
end

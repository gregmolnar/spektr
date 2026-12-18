require "test_helper"
require "tmpdir"

class EndOfLifeTest < Minitest::Test
  def test_warns_on_eol_rails_and_ruby
    app = Spektr::App.new(checks: [Spektr::Checks::EndOfLife])
    app.rails_version = Gem::Version.new("6.1.7")
    app.ruby_version = "2.7.8"
    app.controllers << Spektr::Targets::Controller.new("app/controllers/pages_controller.rb", "class PagesController; end")
    app.models << Spektr::Targets::Model.new("app/models/user.rb", "class User; end")
    app.scan!

    assert_equal 2, app.warnings.size
    assert_equal [
      ["Gemfile.lock", :high, "Rails 6.1.7 is end-of-life and no longer receives security updates"],
      [".ruby-version", :high, "Ruby 2.7.8 is end-of-life and no longer receives security updates"]
    ], app.warnings.map { |w| [w.path, w.confidence, w.message] }
  end

  def test_no_warning_on_supported_rails_and_ruby
    app = Spektr::App.new(checks: [Spektr::Checks::EndOfLife])
    app.rails_version = Gem::Version.new("8.1.0")
    app.ruby_version = "3.4.2"
    app.controllers << Spektr::Targets::Controller.new("app/controllers/pages_controller.rb", "class PagesController; end")
    app.scan!

    assert_empty app.warnings
  end

  def test_no_warning_when_versions_are_unknown
    Dir.mktmpdir do |root|
      app = Spektr::App.new(checks: [Spektr::Checks::EndOfLife], root: root)
      app.controllers << Spektr::Targets::Controller.new("app/controllers/pages_controller.rb", "class PagesController; end")
      app.scan!

      assert_empty app.warnings
    end
  end

  def test_detects_ruby_version_from_gemfile_lock_and_tool_versions
    Dir.mktmpdir do |root|
      File.write(File.join(root, "Gemfile.lock"), <<~LOCK)
        GEM
          specs:
            rails (8.1.0)

        RUBY VERSION
           ruby 3.0.6p216
      LOCK

      app = Spektr::App.new(checks: [Spektr::Checks::EndOfLife], root: root)
      app.controllers << Spektr::Targets::Controller.new("app/controllers/pages_controller.rb", "class PagesController; end")
      app.scan!

      assert_equal [["Gemfile.lock", "Ruby 3.0.6 is end-of-life and no longer receives security updates"]],
                   app.warnings.map { |w| [w.path, w.message] }
    end

    Dir.mktmpdir do |root|
      File.write(File.join(root, ".tool-versions"), "nodejs 20.0.0\nruby 3.1.4\n")

      app = Spektr::App.new(checks: [Spektr::Checks::EndOfLife], root: root)
      app.controllers << Spektr::Targets::Controller.new("app/controllers/pages_controller.rb", "class PagesController; end")
      app.scan!

      assert_equal [[".tool-versions", "Ruby 3.1.4 is end-of-life and no longer receives security updates"]],
                   app.warnings.map { |w| [w.path, w.message] }
    end
  end
end

require "test_helper"
require "tmpdir"

class Ruby2ShellTest < Minitest::Test
  def test_warns_on_vulnerable_versions
    {
      "3.2" => "3.3.14",
      "3.2.4" => "3.3.14",
      "3.3.13" => "3.3.14",
      "3.4.0" => "3.4.13",
      "3.4.8" => "3.4.13",
      "3.4.12" => "3.4.13",
      "4.0.1" => "4.0.10",
      "4.0.9" => "4.0.10"
    }.each do |ruby_version, expected_fix|
      app = scan_with_ruby(ruby_version)
      assert_equal 1, app.warnings.size, "Expected warning for Ruby #{ruby_version}"
      warning = app.warnings.first
      assert_equal :high, warning.confidence
      assert_includes warning.message, "CVE-2026-132825"
      assert_includes warning.message, expected_fix
    end
  end

  def test_no_warning_on_patched_patchless_or_unknown_versions
    %w[3.3 3.3.14 3.4 3.4.13 3.4.14 4.0 4.0.10 4.1.0].each do |ruby_version|
      app = scan_with_ruby(ruby_version)
      assert_empty app.warnings, "Expected no warning for Ruby #{ruby_version}"
    end

    Dir.mktmpdir do |root|
      app = Spektr::App.new(checks: [Spektr::Checks::Ruby2Shell], root: root)
      app.controllers << Spektr::Targets::Controller.new("app/controllers/pages_controller.rb", "class PagesController; end")
      app.scan!
      assert_empty app.warnings
    end
  end

  def test_prefers_gemfile_lock_over_ruby_version_file
    Dir.mktmpdir do |root|
      File.write(File.join(root, ".ruby-version"), "3.4\n")
      File.write(File.join(root, "Gemfile.lock"), <<~LOCK)
        GEM
          specs:
            rails (8.1.0)

        RUBY VERSION
           ruby 3.4.13p195
      LOCK

      app = Spektr::App.new(checks: [Spektr::Checks::Ruby2Shell], root: root)
      app.controllers << Spektr::Targets::Controller.new("app/controllers/pages_controller.rb", "class PagesController; end")
      app.scan!

      assert_equal "3.4.13", app.ruby_version
      assert_equal "Gemfile.lock", app.ruby_version_source
      assert_empty app.warnings
    end
  end

  private

  def scan_with_ruby(version)
    app = Spektr::App.new(checks: [Spektr::Checks::Ruby2Shell])
    app.ruby_version = version
    app.controllers << Spektr::Targets::Controller.new("app/controllers/pages_controller.rb", "class PagesController; end")
    app.scan!
    app
  end
end

require "test_helper"
require "tmpdir"
require "fileutils"

class AppTest < Minitest::Test
  def test_it_loads_files
    app = Spektr::App.new(checks: Spektr::Checks.load, root: "./test/apps/rails6.1")
    app.load
    assert_equal 2, app.controllers.size
    assert_equal 2, app.models.size
    assert_equal 3, app.views.size
    assert_equal 0, app.lib_files.size
    # helpers, jobs, mailers and channels
    assert_equal 6, app.app_files.size
    # application.rb, boot.rb, environment.rb, puma.rb, spring.rb (routes.rb is loaded separately)
    assert_equal 5, app.config_files.size
  end

  def test_rails_version_falls_back_to_rails_components
    app = Spektr::App.new(checks: [])
    app.gem_specs = [Bundler::LazySpecification.new("railties", "5.0.7.2", "ruby")]
    assert_equal Gem::Version.new("5.0.7.2"), app.rails_version
  end

  def test_files_are_loaded_only_once
    app = Spektr::App.new(checks: Spektr::Checks.load, root: "./test/apps/rails6.1")
    app.load
    paths = app.targets.map(&:path)
    assert_equal paths.uniq, paths
  end

  def test_it_scans_files_outside_controllers_models_and_views
    Dir.mktmpdir do |root|
      write(root, "app/helpers/admin_helper.rb", <<~CODE)
        module AdminHelper
          def run_snippet
            eval(params[:code])
          end
        end
      CODE
      write(root, "app/jobs/import_job.rb", <<~CODE)
        class ImportJob
          def perform
            system("import \#{params[:file]}")
          end
        end
      CODE
      write(root, "config/application.rb", <<~CODE)
        Rails.application.configure do
          config.consider_all_requests_local = true
        end
      CODE
      write(root, "config/environments/development.rb", <<~CODE)
        Rails.application.configure do
          config.consider_all_requests_local = true
        end
      CODE

      app = Spektr::App.new(checks: Spektr::Checks.load, root: root).load.scan!
      paths = app.warnings.map(&:path)

      assert_includes paths, "/app/helpers/admin_helper.rb"
      assert_includes paths, "/app/jobs/import_job.rb"
      assert_includes paths, "/config/application.rb"
      refute_includes paths, "/config/environments/development.rb"
    end
  end

  private

  def write(root, path, content)
    full_path = File.join(root, path)
    FileUtils.mkdir_p(File.dirname(full_path))
    File.write(full_path, content)
  end
end

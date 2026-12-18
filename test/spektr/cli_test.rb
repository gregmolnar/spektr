require "test_helper"
require "tmpdir"
require "fileutils"
require "open3"
require "json"

class CliTest < Minitest::Test
  BIN = File.expand_path("../../bin/spektr", __dir__)

  def test_min_confidence_and_exit_codes_for_json_and_sarif
    Dir.mktmpdir do |root|
      write(root, "app/controllers/posts_controller.rb", <<~RUBY)
        class PostsController < ApplicationController
          def create
            params.require(:post).permit(:account_id)
          end
        end
      RUBY

      # Medium finding present: default (--min-confidence low) exits 1
      stdout, _stderr, status = Open3.capture3("ruby", BIN, root, "--output_format", "json")
      assert_equal 1, status.exitstatus
      data = JSON.parse(stdout)
      assert_equal 1, data["advisories"].size
      assert_equal "medium", data["advisories"].first["confidence"]
      assert_equal "Mass Assignment", data["advisories"].first["type"]

      # Filtering to high excludes the medium finding and exits 0
      stdout, _stderr, status = Open3.capture3("ruby", BIN, root, "--output_format", "json", "--min-confidence", "high")
      assert_equal 0, status.exitstatus
      data = JSON.parse(stdout)
      assert_empty data["advisories"]

      # SARIF output exits 1 when findings match
      stdout, _stderr, status = Open3.capture3("ruby", BIN, root, "--output_format", "sarif")
      assert_equal 1, status.exitstatus
      sarif = JSON.parse(stdout)
      assert_equal "2.1.0", sarif["version"]
      assert_equal 1, sarif["runs"].first["results"].size
      assert_equal "warning", sarif["runs"].first["results"].first["level"]
      assert_equal "app/controllers/posts_controller.rb",
                   sarif["runs"].first["results"].first["locations"].first["physicalLocation"]["artifactLocation"]["uri"]
    end
  end

  def test_invalid_min_confidence_exits_with_code_2
    _stdout, stderr, status = Open3.capture3("ruby", BIN, "--min-confidence", "bogus")
    assert_equal 2, status.exitstatus
    assert_includes stderr, "bogus"
  end

  private

  def write(root, path, content)
    full_path = File.join(root, path)
    FileUtils.mkdir_p(File.dirname(full_path))
    File.write(full_path, content)
  end
end

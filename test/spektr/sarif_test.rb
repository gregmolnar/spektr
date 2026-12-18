require "test_helper"

class SarifTest < Minitest::Test
  def test_generates_valid_sarif_2_1_0_structure
    report = {
      advisories: [
        {
          name: "SQL Injection",
          type: "SQL Injection",
          confidence: "high",
          description: "Possible SQL Injection at where",
          path: "/app/controllers/users_controller.rb",
          location: 12,
          line: 'User.where("name = #{params[:name]}")',
          check: "Spektr::Checks::Sqli",
          fingerprint: "abc123"
        },
        {
          name: "Force SSL",
          type: "Configuration",
          confidence: "medium",
          description: "config.force_ssl is not enabled in production",
          path: "config/environments/production.rb",
          location: nil,
          line: nil,
          check: "Spektr::Checks::ForceSsl",
          fingerprint: "def456"
        },
        {
          name: "Command Injection",
          type: "Command Injection",
          confidence: "low",
          description: "Command injection in system",
          path: "./lib/runner.rb",
          location: 5,
          line: "system(cmd)",
          check: "Spektr::Checks::CommandInjection",
          fingerprint: "ghi789"
        }
      ]
    }

    sarif = Spektr::Sarif.generate(report)
    assert_equal "2.1.0", sarif["version"]
    assert_equal "https://json.schemastore.org/sarif-2.1.0.json", sarif["$schema"]

    run = sarif["runs"].first
    driver = run["tool"]["driver"]
    assert_equal "Spektr", driver["name"]
    assert_equal Spektr::VERSION, driver["version"]
    assert_equal 3, driver["rules"].size
    assert_equal "Sqli", driver["rules"].first["name"]
    assert_equal ["security", "SQL Injection"], driver["rules"].first["properties"]["tags"]

    results = run["results"]
    assert_equal 3, results.size

    sqli = results[0]
    assert_equal "Spektr::Checks::Sqli", sqli["ruleId"]
    assert_equal "error", sqli["level"]
    assert_equal "app/controllers/users_controller.rb", sqli["locations"][0]["physicalLocation"]["artifactLocation"]["uri"]
    assert_equal({ "startLine" => 12 }, sqli["locations"][0]["physicalLocation"]["region"])
    assert_equal({ "primaryLocationLineHash" => "abc123" }, sqli["partialFingerprints"])
    assert_equal({ "confidence" => "high", "type" => "SQL Injection" }, sqli["properties"])

    force_ssl = results[1]
    assert_equal "warning", force_ssl["level"]
    assert_equal "config/environments/production.rb", force_ssl["locations"][0]["physicalLocation"]["artifactLocation"]["uri"]
    refute force_ssl["locations"][0]["physicalLocation"].key?("region")

    cmd = results[2]
    assert_equal "note", cmd["level"]
    assert_equal "lib/runner.rb", cmd["locations"][0]["physicalLocation"]["artifactLocation"]["uri"]
  end
end

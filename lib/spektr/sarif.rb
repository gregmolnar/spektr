module Spektr
  # Converts a Spektr report hash into SARIF 2.1.0 for GitHub Code Scanning.
  class Sarif
    SCHEMA = "https://json.schemastore.org/sarif-2.1.0.json"
    VERSION = "2.1.0"
    INFORMATION_URI = "https://github.com/gregmolnar/spektr"

    CONFIDENCE_TO_LEVEL = {
      "high" => "error",
      "medium" => "warning",
      "low" => "note"
    }.freeze

    def self.generate(report)
      new(report).to_h
    end

    def initialize(report)
      @report = report
    end

    def to_h
      advisories = @report[:advisories] || []
      {
        "$schema" => SCHEMA,
        "version" => VERSION,
        "runs" => [
          {
            "tool" => {
              "driver" => {
                "name" => "Spektr",
                "version" => Spektr::VERSION,
                "informationUri" => INFORMATION_URI,
                "rules" => build_rules(advisories)
              }
            },
            "results" => advisories.map { |advisory| build_result(advisory) }
          }
        ]
      }
    end

    private

    def build_rules(advisories)
      seen = {}
      advisories.each do |advisory|
        rule_id = advisory[:check]
        next if seen.key?(rule_id)

        tags = ["security"]
        tags << advisory[:type] if advisory[:type] && !advisory[:type].empty?

        seen[rule_id] = {
          "id" => rule_id,
          "name" => rule_id.to_s.split("::").last,
          "shortDescription" => { "text" => advisory[:name].to_s },
          "properties" => { "tags" => tags.uniq }
        }
      end
      seen.values
    end

    def build_result(advisory)
      physical_location = {
        "artifactLocation" => {
          "uri" => normalize_uri(advisory[:path])
        }
      }
      if advisory[:location].is_a?(Integer) && advisory[:location] >= 1
        physical_location["region"] = { "startLine" => advisory[:location] }
      end

      result = {
        "ruleId" => advisory[:check],
        "level" => CONFIDENCE_TO_LEVEL.fetch(advisory[:confidence].to_s, "warning"),
        "message" => { "text" => advisory[:description].to_s },
        "locations" => [{ "physicalLocation" => physical_location }],
        "properties" => {
          "confidence" => advisory[:confidence].to_s,
          "type" => advisory[:type].to_s
        }
      }
      if advisory[:fingerprint]
        result["partialFingerprints"] = { "primaryLocationLineHash" => advisory[:fingerprint] }
      end
      result
    end

    def normalize_uri(path)
      path.to_s.delete_prefix("./").delete_prefix("/")
    end
  end
end

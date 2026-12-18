require "date"

module Spektr
  class Checks
    # Detects end-of-life Rails and Ruby versions that no longer receive
    # security updates.
    class EndOfLife < Base
      RAILS_EOL = {
        "6.1" => Date.new(2024, 10, 1),
        "7.0" => Date.new(2025, 4, 1),
        "7.1" => Date.new(2025, 10, 1),
        "7.2" => Date.new(2026, 8, 9),
        "8.0" => Date.new(2026, 11, 7),
        "8.1" => Date.new(2027, 10, 22)
      }.freeze
      MIN_TRACKED_RAILS = Gem::Version.new("6.1")

      RUBY_EOL = {
        "2.7" => Date.new(2023, 3, 31),
        "3.0" => Date.new(2024, 4, 23),
        "3.1" => Date.new(2025, 3, 31),
        "3.2" => Date.new(2026, 3, 31),
        "3.3" => Date.new(2027, 3, 31),
        "3.4" => Date.new(2028, 3, 31),
        "4.0" => Date.new(2029, 3, 31)
      }.freeze
      MIN_TRACKED_RUBY = Gem::Version.new("2.7")

      def initialize(app, target)
        super
        @name = "End of Life"
        @type = "Unmaintained Dependency"
      end

      def target_affected?
        true
      end

      def run
        return unless super

        check_rails_version
        check_ruby_version
      end

      private

      def check_rails_version
        version = @app.rails_version
        return unless version && eol?(version, RAILS_EOL, MIN_TRACKED_RAILS)

        warn! "Gemfile.lock", self, nil, "Rails #{version} is end-of-life and no longer receives security updates", :high
      end

      def check_ruby_version
        raw = @app.ruby_version
        return unless raw

        version = parse_version(raw)
        return unless version && eol?(version, RUBY_EOL, MIN_TRACKED_RUBY)

        warn! @app.ruby_version_source, self, nil, "Ruby #{version} is end-of-life and no longer receives security updates", :high
      end

      def eol?(version, table, min_tracked, today: Date.today)
        ver = parse_version(version)
        return false unless ver
        return true if ver < min_tracked

        minor = ver.segments.first(2).join(".")
        eol_date = table[minor]
        !!(eol_date && today >= eol_date)
      end

      def parse_version(value)
        return value if value.is_a?(Gem::Version)

        extracted = value.to_s[/\d+\.\d+(?:\.\d+)?/]
        extracted && Gem::Version.new(extracted)
      end
    end
  end
end

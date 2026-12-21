module Spektr
  class Checks
    # Detects Ruby versions vulnerable to CVE-2026-132825 (Ruby2Shell),
    # a critical heap buffer overflow in string case conversion.
    class Ruby2Shell < Base
      def initialize(app, target)
        super
        @name = "Ruby2Shell (CVE-2026-132825)"
        @type = "Remote Code Execution"
      end

      def target_affected?
        true
      end

      def run
        return unless super

        version = parse_version(@app.ruby_version)
        return unless version

        fixed = fixed_version_for(version)
        return unless fixed

        warn!(
          @app.ruby_version_source,
          self,
          nil,
          "Ruby #{version} has a critical remote code execution vulnerability (CVE-2026-132825). Upgrade to Ruby #{fixed} or later",
          :high
        )
      end

      private

      def fixed_version_for(version)
        if version < Gem::Version.new("3.3.0")
          "3.3.14"
        elsif version.segments.size < 3
          nil
        elsif version < Gem::Version.new("3.3.14")
          "3.3.14"
        elsif version >= Gem::Version.new("3.4.0") && version < Gem::Version.new("3.4.13")
          "3.4.13"
        elsif version >= Gem::Version.new("4.0.0") && version < Gem::Version.new("4.0.10")
          "4.0.10"
        end
      end

      def parse_version(value)
        return nil if value.nil?
        return value if value.is_a?(Gem::Version)

        extracted = value.to_s[/\d+\.\d+(?:\.\d+)?/]
        extracted && Gem::Version.new(extracted)
      end
    end
  end
end

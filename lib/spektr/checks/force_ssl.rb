module Spektr
  class Checks
    # Detects when config.force_ssl is disabled or not enabled in production.
    class ForceSsl < Base
      def initialize(app, target)
        super
        @name = "Force SSL"
        @type = "Configuration"
        @targets = ["Spektr::Targets::Config"]
      end

      def run
        return unless super

        call = @target.find_calls(:force_ssl=).last
        if call
          arg = call.arguments&.arguments&.first
          if arg.is_a?(Prism::FalseNode)
            warn! @target, self, call.location, "config.force_ssl is disabled in production", :high
          end
        elsif !enabled_in_config_files?
          warn! @target, self, nil, "config.force_ssl is not enabled in production", :medium
        end
      end

      private

      def enabled_in_config_files?
        @app.config_files.any? do |config_file|
          call = config_file.find_calls(:force_ssl=).last
          call && !call.arguments&.arguments&.first.is_a?(Prism::FalseNode)
        end
      end
    end
  end
end

module Spektr
  class Checks
    class JsonEntityEscape < Base

      def initialize(app, target)
        super
        @name = "HTML escaping is disabled for JSON output"
        @type = "Cross-Site Scripting"
        @targets = ["Spektr::Targets::Config", "Spektr::Targets::Base"]
      end

      def run
        return unless super
        if @app.production_config
          config = @app.production_config.find_calls(:escape_html_entities_in_json=).first
        end
        if config and full_receiver(config) == "config.active_support" && config.arguments.arguments.first.type == :false_node
          warn! @app.production_config.path, self, nil, "HTML entities in JSON are not escaped by default"
        end

        @target.find_calls(:escape_html_entities_in_json=, :ActiveSupport).each do |call|
          warn! @target, self, call.location, "HTML entities in JSON are not escaped by default" if disables?(call)
        end
        @target.find_calls(:escape_html_entities_in_json=, :'JSON::Encoding').each do |call|
          if full_receiver(call) == 'ActiveSupport.JSON.Encoding' && disables?(call)
            warn! @target, self, call.location, "HTML entities in JSON are not escaped by default"
          end
        end
      end

      def disables?(call)
        call.arguments&.arguments&.first.is_a?(Prism::FalseNode)
      end
    end
  end
end

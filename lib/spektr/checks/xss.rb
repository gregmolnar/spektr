module Spektr
  class Checks
    class Xss < Base
      # Output of these is escaped for HTML.
      ESCAPING_METHODS = %i[h html_escape html_escape_once sanitize strip_tags].freeze

      def initialize(app, target)
        super
        @name = "XSS"
        @type = "Cross-Site Scripting"
        @targets = ["Spektr::Targets::Base", "Spektr::Targets::Controller", "Spektr::Targets::View"]
      end

      # TODO: tests for haml, xml, js
      def run
        return unless super

        (@target.find_calls(:safe_expr_append=) + @target.find_calls(:raw)).each do |call|
          ::Spektr.logger.debug "Checking arguments in #{@target.path} at line #{call.location.start_line}"
          call.arguments&.arguments&.each { |argument| check_output(argument, call) }
        end

        @target.find_calls(:html_safe).each do |call|
          ::Spektr.logger.debug "Checking receiver in #{@target.path} at line #{call.location.start_line}"
          check_output(call.receiver, call)
        end
      end

      private

      def check_output(node, call)
        return if node.nil? || escaped?(node)

        if user_input?(node)
          warn! @target, self, call.location, "Cross-Site Scripting: Unescaped user input"
        elsif model_attribute?(node)
          name = node.respond_to?(:name) ? " #{node.name}" : ""
          warn! @target, self, call.location, "Cross-Site Scripting: Unescaped model attribute#{name}", :medium
        end
      end

      def escaped?(node)
        return false unless node.is_a?(Prism::CallNode)

        ESCAPING_METHODS.include?(node.name) || (node.name == :to_json && json_escapes_html?)
      end

      # Rails escapes HTML characters in JSON output unless it is turned off.
      def json_escapes_html?
        return @app.json_escapes_html unless @app.json_escapes_html.nil?

        disabled = [@app.production_config, *@app.initializers, *@app.config_files].compact.any? do |config|
          config.find_calls(:escape_html_entities_in_json=).any? do |call|
            call.arguments&.arguments&.first.is_a?(Prism::FalseNode)
          end
        end
        @app.json_escapes_html = !disabled
      end
    end
  end
end

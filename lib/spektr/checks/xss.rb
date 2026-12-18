module Spektr
  class Checks
    class Xss < Base
      def initialize(app, target)
        super
        @name = "XSS"
        @type = "Cross-Site Scripting"
        @targets = ["Spektr::Targets::Base", "Spektr::Targets::Controller", "Spektr::Targets::View"]
      end

      # TODO: tests for haml, xml, js
      # TODO: add check for raw calls
      def run
        return unless super
        calls = @target.find_calls(:safe_expr_append=)
        calls.concat(@target.find_calls(:raw))
        calls.each do |call|
          ::Spektr.logger.debug "Checking arguments in #{@target.path} at line #{call.location.start_line}"
          call.arguments&.arguments&.each do |argument|
            if user_input?(argument)
              warn! @target, self, call.location, "Cross-Site Scripting: Unescaped user input"
            end
            if model_attribute?(argument)
              warn! @target, self, call.location, "Cross-Site Scripting: Unescaped model attribute"
            end
          end
        end
        calls.each do |call|
          ::Spektr.logger.debug "Checking arguments in #{@target.path} at line #{call.location.start_line}"
          call.arguments&.arguments&.each do |argument|
            if user_input?(argument)
              warn! @target, self, call.location, "Cross-Site Scripting: Unescaped user input"
            end
            if model_attribute?(argument)
              warn! @target, self, call.location, "Cross-Site Scripting: Unescaped model attribute"
            end
          end
        end
        calls = @target.find_calls(:html_safe)
        calls.each do |call|
          ::Spektr.logger.debug "Checking arguments in #{@target.path} at line #{call.location.start_line}"
          if user_input?(call.receiver)
            warn! @target, self, call.location, "Cross-Site Scripting: Unescaped user input"
          end
          if model_attribute?(call.receiver)
            name = if call.receiver.respond_to?(:name)
                     call.receiver.name
                   else
                     ""
                   end
            warn! @target, self, call.location, "Cross-Site Scripting: Unescaped model attribute #{name}"
          end
        end
      end
    end
  end
end

module Spektr
  class Checks
    # Detects user input used as a session key (session[params[:k]] = ...) or
    # merged directly into session.
    class SessionManipulation < Base
      def initialize(app, target)
        super
        @name = "Session Manipulation"
        @type = "Session Setting"
        @targets = ["Spektr::Targets::Controller", "Spektr::Targets::Base"]
      end

      def run
        return unless super

        @target.find_calls(:[]=).each do |call|
          next unless session_receiver?(call.receiver)

          key = call.arguments&.arguments&.first
          next unless key && user_input?(key) && !allowlisted?(key, call)

          warn! @target, self, call.location, "User supplied value used as session key", :high
        end

        @target.find_calls(:store).each do |call|
          next unless session_receiver?(call.receiver)

          key = call.arguments&.arguments&.first
          next unless key && user_input?(key) && !allowlisted?(key, call)

          warn! @target, self, call.location, "User supplied value used as session key", :high
        end

        %i[merge! update].each do |method|
          @target.find_calls(method).each do |call|
            next unless session_receiver?(call.receiver)

            arg = call.arguments&.arguments&.first
            next unless arg && user_input?(arg)

            warn! @target, self, call.location, "User supplied value merged into session", :high
          end
        end
      end

      private

      def session_receiver?(node)
        node.is_a?(Prism::CallNode) && node.name == :session && node.receiver.nil? && node.arguments.nil?
      end
    end
  end
end

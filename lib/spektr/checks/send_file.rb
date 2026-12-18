module Spektr
  class Checks
    # send_file with a user supplied path can read any file the app can,
    # such as config/master.key or /etc/passwd.
    class SendFile < Base
      def initialize(app, target)
        super
        @name = "File access in send_file"
        @type = "Information Disclosure"
        @targets = ["Spektr::Targets::Controller"]
      end

      def run
        return unless super

        @target.find_calls(:send_file).each do |call|
          next if call.receiver

          path = call.arguments&.arguments&.first
          next unless path && user_path?(path)

          warn! @target, self, call.location, "Possible path traversal: user supplied value in send_file"
        end
      end

      private

      # User input in a path, unless reduced to a file name by File.basename.
      def user_path?(node)
        case node
        when Prism::InterpolatedStringNode
          node.parts.any? do |part|
            part.is_a?(Prism::EmbeddedStatementsNode) ? user_path?(last_expression(part.statements)) : user_input?(part)
          end
        when Prism::CallNode
          return false if basename?(node)
          if %i[join +].include?(node.name) || (node.name == :new && node.receiver&.slice == "Pathname")
            return [node.receiver, *node.arguments&.arguments].compact.any? { |part| user_path?(part) } if node.name == :+ || node.name == :new
            return node.arguments&.arguments&.any? { |part| user_path?(part) } if node.receiver&.slice == "File"
            return user_path?(node.receiver) || node.arguments&.arguments&.any? { |part| user_path?(part) }
          end

          user_input?(node)
        when Prism::LocalVariableReadNode
          value = resolve_value(node)
          value.equal?(node) ? user_input?(node) : user_path?(value)
        else
          user_input?(node)
        end
      end

      def basename?(node)
        node.name == :basename && %w[File Pathname].include?(node.receiver&.slice)
      end
    end
  end
end

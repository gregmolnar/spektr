module Spektr
  class Checks
    # Detects Pathname#join / Rails.root.join with user input, where an absolute
    # path argument drops the prefix and ".." traverses outside the base directory.
    class PathnameTraversal < Base
      def initialize(app, target)
        super
        @name = "Pathname Traversal"
        @type = "File Access"
        @targets = [
          "Spektr::Targets::Base",
          "Spektr::Targets::Controller",
          "Spektr::Targets::Model",
          "Spektr::Targets::View"
        ]
      end

      def run
        return unless super

        @target.find_calls(:join).each do |call|
          next unless pathname_receiver?(call.receiver)

          args = call.arguments&.arguments || []
          next unless args.any? { |arg| unsafe_argument?(arg, call) }

          warn! @target, self, call.location, "Possible path traversal: user supplied value in Pathname#join", :high
        end
      end

      private

      def unsafe_argument?(arg, call)
        return false if safe_basename?(arg)
        return false if allowlisted?(arg, call)

        user_input?(arg)
      end

      def safe_basename?(node)
        resolved = resolve_value(node)
        resolved.is_a?(Prism::CallNode) &&
          resolved.name == :basename &&
          resolved.receiver.is_a?(Prism::ConstantReadNode) &&
          resolved.receiver.name == :File
      end

      def pathname_receiver?(node, depth = 0)
        return false if node.nil? || depth > 4

        case node
        when Prism::CallNode
          if %i[root public_path].include?(node.name) && constant_name?(node.receiver, "Rails")
            true
          elsif node.name == :new && constant_name?(node.receiver, "Pathname")
            true
          elsif node.name == :Pathname && node.receiver.nil?
            true
          elsif node.name == :join && node.receiver
            pathname_receiver?(node.receiver, depth + 1)
          else
            false
          end
        when Prism::LocalVariableReadNode
          write = latest_assignment(node)
          write&.value ? pathname_receiver?(write.value, depth + 1) : false
        else
          false
        end
      end

      def constant_name?(node, expected)
        case node
        when Prism::ConstantReadNode
          node.name.to_s == expected
        when Prism::ConstantPathNode
          node.full_name.delete_prefix("::") == expected
        else
          false
        end
      rescue Prism::ConstantPathNode::DynamicPartsInConstantPathError
        false
      end
    end
  end
end

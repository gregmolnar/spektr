module Spektr
  class Checks
    # Detects user input interpolated into a regular expression or passed to
    # Regexp.new / Regexp.compile without Regexp.escape (ReDoS).
    class RegexDos < Base
      def initialize(app, target)
        super
        @name = "Regex DoS"
        @type = "Denial of Service"
        @targets = [
          "Spektr::Targets::Base",
          "Spektr::Targets::Controller",
          "Spektr::Targets::Model",
          "Spektr::Targets::View"
        ]
      end

      def run
        return unless super

        check_interpolated_regexes if @target.ast
        check_regexp_constructors
      end

      private

      def check_interpolated_regexes
        walk = lambda do |node|
          if node.is_a?(Prism::InterpolatedRegularExpressionNode)
            check_interpolated_regex(node)
          end
          node.compact_child_nodes.each(&walk)
        end
        walk.call(@target.ast.value)
      end

      def check_interpolated_regex(node)
        unsafe = node.parts.any? do |part|
          next false unless part.is_a?(Prism::EmbeddedStatementsNode)

          expr = last_expression(part.statements)
          expr && !regexp_escaped?(expr) && user_input?(expr)
        end
        return unless unsafe

        warn! @target, self, node.location, "User supplied value interpolated into regular expression (possible ReDoS)", :medium
      end

      def check_regexp_constructors
        (%i[new compile].flat_map { |m| @target.find_calls(m, :Regexp) }).each do |call|
          arg = call.arguments&.arguments&.first
          next unless arg
          next if regexp_escaped?(arg) || allowlisted?(arg, call)
          next unless user_input?(arg)

          warn! @target, self, call.location, "User supplied value passed to Regexp.#{call.name} (possible ReDoS)", :medium
        end
      end

      def regexp_escaped?(node)
        resolved = resolve_value(node)
        return false unless resolved.is_a?(Prism::CallNode)
        return false unless %i[escape quote].include?(resolved.name)

        receiver = resolved.receiver
        (receiver.is_a?(Prism::ConstantReadNode) && receiver.name == :Regexp) ||
          (receiver.is_a?(Prism::ConstantPathNode) && receiver.full_name.delete_prefix("::") == "Regexp")
      rescue Prism::ConstantPathNode::DynamicPartsInConstantPathError
        false
      end
    end
  end
end

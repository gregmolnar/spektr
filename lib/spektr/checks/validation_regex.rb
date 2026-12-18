module Spektr
  class Checks
    # Detects ActiveModel format validations using ^ or $ instead of \A and \z,
    # which match line boundaries rather than the start/end of the string.
    class ValidationRegex < Base
      def initialize(app, target)
        super
        @name = "Format Validation"
        @type = "Format Validation"
        @targets = ["Spektr::Targets::Model", "Spektr::Targets::Base"]
      end

      def run
        return unless super

        check_validates
        check_validates_format_of
      end

      private

      def check_validates
        @target.find_calls(:validates).each do |call|
          format_value = option_value(call, "format")
          next unless format_value

          extract_regex_nodes(format_value).each do |regex_node|
            check_regex(regex_node, call.location)
          end
        end
      end

      def check_validates_format_of
        @target.find_calls(:validates_format_of).each do |call|
          %w[with without].each do |key|
            value = option_value(call, key)
            check_regex(value, call.location) if value
          end
        end
      end

      def extract_regex_nodes(node)
        case node
        when Prism::HashNode, Prism::KeywordHashNode
          node.elements.filter_map do |element|
            next unless element.is_a?(Prism::AssocNode)
            next unless %w[with without].include?(key_name(element.key))

            element.value
          end
        else
          [node]
        end
      end

      def check_regex(node, location)
        resolved = resolve_regex(node)
        return unless resolved

        if unsafe_regex?(resolved)
          warn! @target, self, location, "Insufficient validation for format regex: use \\A and \\z instead of ^ and $", :medium
        end
      end

      def resolve_regex(node)
        case node
        when Prism::RegularExpressionNode, Prism::InterpolatedRegularExpressionNode
          node
        when Prism::ConstantReadNode
          local_constants[node.name]
        end
      end

      def local_constants
        @local_constants ||= begin
          constants = {}
          if @target.ast
            walk = lambda do |n|
              if n.is_a?(Prism::ConstantWriteNode) &&
                 (n.value.is_a?(Prism::RegularExpressionNode) || n.value.is_a?(Prism::InterpolatedRegularExpressionNode))
                constants[n.name] = n.value
              end
              n.compact_child_nodes.each(&walk)
            end
            walk.call(@target.ast.value)
          end
          constants
        end
      end

      def unsafe_regex?(node)
        extended = node.respond_to?(:extended?) && node.extended?
        case node
        when Prism::RegularExpressionNode
          has_line_anchor?(node.unescaped, extended: extended)
        when Prism::InterpolatedRegularExpressionNode
          node.parts.any? do |part|
            part.is_a?(Prism::StringNode) && has_line_anchor?(part.unescaped, extended: extended)
          end
        else
          false
        end
      end

      def has_line_anchor?(pattern, extended: false)
        escaped = false
        char_class_depth = 0
        in_comment = false

        pattern.each_char do |ch|
          if in_comment
            in_comment = false if ch == "\n"
            next
          end

          if escaped
            escaped = false
            next
          end

          case ch
          when "\\"
            escaped = true
          when "#"
            in_comment = true if extended && char_class_depth.zero?
          when "["
            char_class_depth += 1
          when "]"
            char_class_depth -= 1 if char_class_depth > 0
          when "^", "$"
            return true if char_class_depth.zero?
          end
        end

        false
      end

      def option_value(call, target_key)
        (call.arguments&.arguments || []).each do |arg|
          next unless arg.is_a?(Prism::HashNode) || arg.is_a?(Prism::KeywordHashNode)

          arg.elements.each do |element|
            next unless element.is_a?(Prism::AssocNode)
            return element.value if key_name(element.key) == target_key
          end
        end
        nil
      end

      def key_name(node)
        case node
        when Prism::SymbolNode, Prism::StringNode
          node.unescaped
        end
      end
    end
  end
end

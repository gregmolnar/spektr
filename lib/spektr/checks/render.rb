module Spektr
  class Checks
    # Dynamic render paths: render params[:page] lets users pick which
    # template, partial or file is rendered.
    class Render < Base
      # Options naming what is rendered.
      PATH_OPTIONS = %w[template partial action file].freeze

      def initialize(app, target)
        super
        @name = "Dynamic render path"
        @type = "Information Disclosure"
        @targets = ["Spektr::Targets::Controller", "Spektr::Targets::View"]
      end

      def run
        return unless super

        %i[render render_to_string].each do |method|
          @target.find_calls(method).each do |call|
            next if call.receiver

            check_render(call)
          end
        end
      end

      private

      def check_render(call)
        arguments = call.arguments&.arguments || []
        path = arguments.first
        option = nil
        if hash?(path)
          option, path = path_option(path)
        end
        return if path.nil? || allowlisted_ternary?(path) || !user_input?(path) || allowlisted?(path, call)

        confidence = option == "file" || !prefixed?(path) ? :high : :medium
        warn! @target, self, call.location, "Dynamic render path: user supplied value in #{call.name}#{" #{option}:" if option}", confidence
      end

      # PAGES.include?(params[:page]) ? params[:page] : "about"
      def allowlisted_ternary?(node)
        return false unless node.is_a?(Prism::IfNode) || node.is_a?(Prism::UnlessNode)

        check = node.predicate
        return false unless check.is_a?(Prism::CallNode) && check.name == :include? && check.receiver

        checked = check.arguments&.arguments&.first&.slice
        allowed = node.is_a?(Prism::IfNode) ? node.statements : node.else_clause&.statements
        other = node.is_a?(Prism::IfNode) ? node.subsequent : node.statements
        other = other.statements if other.is_a?(Prism::ElseNode)
        last_expression(allowed)&.slice == checked && !(other && user_input?(last_expression(other)))
      end

      def path_option(hash)
        hash.elements.each do |element|
          next unless element.is_a?(Prism::AssocNode) && element.key.is_a?(Prism::SymbolNode)
          return [element.key.unescaped, element.value] if PATH_OPTIONS.include?(element.key.unescaped)
        end
        nil
      end

      # "pages/#{params[:page]}" stays in a directory, but can still reach
      # other templates in it.
      def prefixed?(node)
        node = resolve_value(node)
        node.is_a?(Prism::InterpolatedStringNode) && node.parts.first.is_a?(Prism::StringNode) && !node.parts.first.unescaped.empty?
      end

      def hash?(node)
        node.is_a?(Prism::KeywordHashNode) || node.is_a?(Prism::HashNode)
      end
    end
  end
end

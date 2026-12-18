module Spektr
  class Checks
    # User input compiled as a template runs Ruby on the server:
    # render inline: params[:template] or ERB.new(params[:template]).result.
    class TemplateInjection < Base
      def initialize(app, target)
        super
        @name = "Server side template injection"
        @type = "Remote Code Execution"
        @targets = ["Spektr::Targets::Base", "Spektr::Targets::Controller", "Spektr::Targets::Model", "Spektr::Targets::View"]
      end

      def run
        return unless super

        %i[render render_to_string].each do |method|
          @target.find_calls(method).each do |call|
            inline = option(call, :inline)
            report(call, inline, "Template injection: user supplied value in render inline:") if inline
          end
        end
        %i[ERB Erubi Erubis].each do |engine|
          @target.find_calls(:new, engine).each do |call|
            report(call, call.arguments&.arguments&.first, "Template injection: user supplied value compiled by #{engine}")
          end
        end
        engine_constructors.each do |call|
          report(call, call.arguments&.arguments&.first, "Template injection: user supplied value compiled by #{call.receiver.slice}")
        end
      end

      private

      def report(call, template, message)
        return if template.nil? || !user_input?(template)

        warn! @target, self, call.location, message
      end

      # Erubi::Engine.new, Haml::Engine.new, Haml::Template.new, Slim::Template.new
      def engine_constructors
        @target.find_calls(:new).select do |call|
          call.receiver.is_a?(Prism::ConstantPathNode) &&
            %w[Erubi::Engine Erubis::Eruby Haml::Engine Haml::Template Slim::Template].include?(call.receiver.slice)
        end
      end

      def option(call, name)
        call.arguments&.arguments&.each do |argument|
          next unless argument.is_a?(Prism::KeywordHashNode) || argument.is_a?(Prism::HashNode)

          argument.elements.each do |element|
            next unless element.is_a?(Prism::AssocNode) && element.key.is_a?(Prism::SymbolNode)
            return element.value if element.key.unescaped == name.to_s
          end
        end
        nil
      end
    end
  end
end

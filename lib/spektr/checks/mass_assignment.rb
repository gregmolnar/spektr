module Spektr
  class Checks
    class MassAssignment < Base
      def initialize(app, target)
        super
        @name = "Mass Assignment"
        @type = "Input Validation"
        @targets = ["Spektr::Targets::Controller"]
      end

      def run
        return unless super

        model_names = @app.models.flat_map { |model| [model.definition_name, model.name] }.compact.uniq
        calls = []
        model_names.each do |receiver|
          %i[new build create].each do |method|
            calls.concat @target.find_calls(method, receiver.to_sym)
          end
        end
        calls.uniq!
        calls.each do |call|
          argument = call.arguments&.arguments&.first
          next if argument.nil?

          ::Spektr.logger.debug "Mass assignment check at #{call.location.start_line}"
          warn! @target, self, call.location, "Mass assignment" if unpermitted_attributes?(argument)
        end

        @target.find_calls(:permit!).each do |call|
          unless call.arguments
            warn! @target, self, call.location, "permit! allows any keys, use it with caution!", :medium
          end
        end
      end

      private

      # Attributes taken from params without `permit`. Explicitly listed
      # attributes (`Post.new(title: params[:title])`) and permitted params are
      # fine; `permit!` is reported separately.
      def unpermitted_attributes?(node)
        value = resolve_value(node)
        case value
        when Prism::HashNode, Prism::KeywordHashNode
          value.elements.any? do |element|
            element.is_a?(Prism::AssocSplatNode) && params_state(element.value) == :unpermitted
          end
        else
          params_state(node) == :unpermitted
        end
      end
    end
  end
end

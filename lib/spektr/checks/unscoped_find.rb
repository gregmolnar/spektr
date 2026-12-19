module Spektr
  class Checks
    # Detects unscoped Model.find(params[:id]) / Model.find_by(id: params[:id])
    # calls in controllers as a low-confidence IDOR hint.
    class UnscopedFind < Base
      NON_MODELS = %w[Find File Dir Pathname Rails ENV Kernel Object].freeze

      def initialize(app, target)
        super
        @name = "Unscoped Find"
        @type = "Unscoped Find"
        @targets = ["Spektr::Targets::Controller"]
      end

      def run
        return unless super

        check_find_calls
        check_find_by_calls
      end

      private

      def check_find_calls
        @target.find_calls(:find).each do |call|
          next if call.block

          model = model_constant(call.receiver)
          next unless model

          arg = call.arguments&.arguments&.first
          next unless arg && user_input?(arg)

          warn! @target, self, call.location, "Unscoped call to #{model}.find with user supplied value", :low
        end
      end

      def check_find_by_calls
        (%i[find_by find_by!].flat_map { |m| @target.find_calls(m) }).each do |call|
          model = model_constant(call.receiver)
          next unless model

          arg = call.arguments&.arguments&.first
          next unless arg.is_a?(Prism::HashNode) || arg.is_a?(Prism::KeywordHashNode)
          # If other scoping attributes are present (e.g. user: current_user), it is scoped.
          next unless arg.elements.size == 1

          assoc = arg.elements.first
          next unless assoc.is_a?(Prism::AssocNode)

          key = case assoc.key
                when Prism::SymbolNode, Prism::StringNode then assoc.key.unescaped
                end
          next unless key == "id" && user_input?(assoc.value)

          warn! @target, self, call.location, "Unscoped call to #{model}.#{call.name} with user supplied id", :low
        end
      end

      def model_constant(node)
        name = case node
               when Prism::ConstantReadNode then node.name.to_s
               when Prism::ConstantPathNode
                 node.full_name.delete_prefix("::")
               end
        return nil unless name
        return nil if NON_MODELS.include?(name)

        if @app.models.any?
          @app.model_index.model_constant?(name) ? name : nil
        else
          name
        end
      rescue Prism::ConstantPathNode::DynamicPartsInConstantPathError
        nil
      end
    end
  end
end

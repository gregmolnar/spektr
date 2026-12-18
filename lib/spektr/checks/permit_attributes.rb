module Spektr
  class Checks
    # Strong parameters permitting attributes that grant privileges or move a
    # record to another owner: permit(:admin, :role, :account_id).
    class PermitAttributes < Base
      PRIVILEGED = /\A(admin|is_admin|superuser|super_admin|role|roles|role_ids|permissions|banned|verified|confirmed|approved|staff)\z/
      # Foreign keys that can attach a record to someone else's account.
      OWNERSHIP = /\A(account|user|owner|organization|organisation|tenant|team|company|workspace)_id\z/

      def initialize(app, target)
        super
        @name = "Dangerous attributes permitted"
        @type = "Mass Assignment"
        @targets = ["Spektr::Targets::Controller"]
      end

      def run
        return unless super

        (@target.find_calls(:permit) + @target.find_calls(:expect)).each do |call|
          next unless params_receiver?(call.receiver)

          # params.permit(:team_id, :page) is usually a filter; attributes
          # come from params.require(:model) or nested keys.
          required = required?(call.receiver)
          permitted_keys(call.arguments&.arguments || []).each do |key, node, nested|
            confidence =
              if key.match?(PRIVILEGED) then :high
              elsif key.match?(OWNERSHIP) && (required || nested) then :medium
              end
            next unless confidence

            warn! @target, self, node.location, "Potentially dangerous attribute #{key} permitted", confidence
          end
        end
      end

      private

      def params_receiver?(node)
        while node.is_a?(Prism::CallNode)
          return true if node.name == :params && node.receiver.nil?

          node = node.receiver
        end
        false
      end

      def required?(node)
        while node.is_a?(Prism::CallNode)
          return true if %i[require fetch].include?(node.name)

          node = node.receiver
        end
        false
      end

      # permit(:title, :admin, tags: [], comments_attributes: [:body, :user_id])
      # as [key, node, nested?]
      def permitted_keys(nodes, nested = false)
        nodes.flat_map do |node|
          case node
          when Prism::SymbolNode, Prism::StringNode
            [[node.unescaped, node, nested]]
          when Prism::ArrayNode
            permitted_keys(node.elements, nested)
          when Prism::HashNode, Prism::KeywordHashNode
            node.elements.flat_map do |element|
              next [] unless element.is_a?(Prism::AssocNode)

              key = element.key
              own = key.is_a?(Prism::SymbolNode) || key.is_a?(Prism::StringNode) ? [[key.unescaped, key, nested]] : []
              # tags: [] is a list of scalars named by the key; nested attributes list their own keys
              children = element.value.is_a?(Prism::ArrayNode) ? permitted_keys(element.value.elements, true) : []
              children.empty? ? own : children
            end
          else
            []
          end
        end
      end
    end
  end
end

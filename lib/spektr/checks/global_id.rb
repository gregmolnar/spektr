module Spektr
  class Checks
    # Detects unsigned GlobalID lookups with user-supplied input
    # (GlobalID::Locator.locate / locate_many, GlobalID.find, GlobalID.parse(...).find).
    # Passing attacker-controlled strings allows loading arbitrary records from any model
    # (cf. GHSA-2hfv-m83w-6rr5). Use SignedGlobalID / locate_signed instead.
    class GlobalId < Base
      LOCATOR_METHODS = %i[locate locate_many].freeze
      CONSTRUCTOR_METHODS = %i[parse new].freeze

      def initialize(app, target)
        super
        @name = "Unsafe GlobalID"
        @type = "Insecure Deserialization"
        @targets = [
          "Spektr::Targets::Base",
          "Spektr::Targets::Controller",
          "Spektr::Targets::Model",
          "Spektr::Targets::View"
        ]
      end

      def run
        return unless super

        check_locator_calls
        check_global_id_find_calls
        check_parsed_global_id_calls
      end

      private

      def check_locator_calls
        LOCATOR_METHODS.each do |method|
          @target.find_calls(method).each do |call|
            next unless constant_name(call.receiver) == "GlobalID::Locator"

            arg = call.arguments&.arguments&.first
            next unless unsafe_input?(arg, call)

            confidence = has_only_option?(call) ? :medium : :high
            signed_alt = method == :locate ? "locate_signed" : "locate_many_signed"
            warn!(
              @target,
              self,
              call.location,
              "Unsigned GlobalID lookup via GlobalID::Locator.#{method} with user supplied value; use SignedGlobalID (#{signed_alt}) instead",
              confidence
            )
          end
        end
      end

      def check_global_id_find_calls
        @target.find_calls(:find).each do |call|
          next unless constant_name(call.receiver) == "GlobalID"

          arg = call.arguments&.arguments&.first
          next unless unsafe_input?(arg, call)

          confidence = has_only_option?(call) ? :medium : :high
          warn!(
            @target,
            self,
            call.location,
            "Unsigned GlobalID lookup via GlobalID.find with user supplied value; use SignedGlobalID.find instead",
            confidence
          )
        end
      end

      def check_parsed_global_id_calls
        %i[find model_class].each do |method|
          @target.find_calls(method).each do |call|
            source_call = global_id_constructor_call(call.receiver)
            next unless source_call

            arg = source_call.arguments&.arguments&.first
            next unless unsafe_input?(arg, source_call)

            if method == :find
              confidence = has_only_option?(call) ? :medium : :high
              message = "Unsigned GlobalID lookup via GlobalID#find with user supplied value; use SignedGlobalID instead"
            else
              confidence = :high
              message = "Unsafe GlobalID#model_class called on user supplied GlobalID; use SignedGlobalID instead"
            end

            warn!(@target, self, call.location, message, confidence)
          end
        end
      end

      def unsafe_input?(arg, call)
        return false unless arg
        return false if allowlisted?(arg, call)

        user_input?(arg)
      end

      def global_id_constructor_call(node, depth = 0)
        return nil if node.nil? || depth > 4

        case node
        when Prism::CallNode
          if CONSTRUCTOR_METHODS.include?(node.name) && constant_name(node.receiver) == "GlobalID"
            node
          end
        when Prism::LocalVariableReadNode
          write = latest_assignment(node)
          write&.value ? global_id_constructor_call(write.value, depth + 1) : nil
        end
      end

      def has_only_option?(call)
        args = call.arguments&.arguments
        return false unless args

        hash = args.find { |a| a.is_a?(Prism::KeywordHashNode) || a.is_a?(Prism::HashNode) }
        return false unless hash

        hash.elements.any? do |el|
          el.is_a?(Prism::AssocNode) &&
            (el.key.is_a?(Prism::SymbolNode) || el.key.is_a?(Prism::StringNode)) &&
            el.key.unescaped == "only"
        end
      end

      def constant_name(node)
        case node
        when Prism::ConstantReadNode
          node.name.to_s
        when Prism::ConstantPathNode
          node.full_name.delete_prefix("::")
        end
      rescue Prism::ConstantPathNode::DynamicPartsInConstantPathError
        nil
      end
    end
  end
end

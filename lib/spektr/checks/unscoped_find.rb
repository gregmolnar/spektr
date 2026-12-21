module Spektr
  class Checks
    # Detects unscoped Model.find(params[:id]) / Model.find_by(id: params[:id])
    # calls in controllers as a low-confidence IDOR hint.
    class UnscopedFind < Base
      NON_MODELS = %w[Find File Dir Pathname Rails ENV Kernel Object].freeze
      AUTH_METHODS = %i[authorize authorize!].freeze
      BEFORE_CALLBACKS = %i[before_action before_filter prepend_before_action append_before_action].freeze
      SKIP_CALLBACKS = %i[skip_before_action skip_before_filter].freeze
      RESOURCE_AUTH_MACROS = %i[authorize_resource load_and_authorize_resource].freeze
      SKIP_RESOURCE_AUTH_MACROS = %i[skip_authorize_resource skip_authorization_check].freeze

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
          next if authorized?(call, model)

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
          next if authorized?(call, model)

          warn! @target, self, call.location, "Unscoped call to #{model}.#{call.name} with user supplied id", :low
        end
      end

      def authorized?(call, model)
        return true if wrapped_in_authorize?(call)

        refs = assigned_variable(call).merge(model: model)
        definition = @target.def_at(call.location.start_offset)

        if definition.nil?
          callback_call, block = enclosing_before_callback_block(call)
          return false unless callback_call
          return true if scope_authorizes?(block, refs, after_offset: call.location.end_offset)

          actions = actions_for_callback_call(callback_call)
          return false if actions.empty?

          cross_method_refs = refs.except(:lvar)
          return actions.all? { |action_name| action_authorized?(action_name, cross_method_refs) }
        end

        if public_action?(definition)
          return action_authorized?(definition.name, refs, after_offset: call.location.end_offset)
        end

        return true if scope_authorizes?(definition, refs, after_offset: call.location.end_offset)

        cross_method_refs = refs.except(:lvar).merge(method: definition.name)
        affected_actions = (actions_for_callback(definition.name) + actions_calling(definition.name)).uniq
        return false if affected_actions.empty?

        affected_actions.all? { |action_name| action_authorized?(action_name, cross_method_refs) }
      end

      def auth_calls
        @auth_calls ||= @target.calls.select do |c|
          AUTH_METHODS.include?(c.name) && (c.receiver.nil? || c.receiver.is_a?(Prism::SelfNode))
        end
      end

      def wrapped_in_authorize?(call)
        offset = call.location.start_offset
        auth_calls.any? { |auth| auth.arguments && @target.covers?(auth.arguments, offset) }
      end

      def assigned_variable(call)
        scope = @target.def_at(call.location.start_offset)

        ivar = @target.ivar_writes.find do |write|
          @target.def_at(write.start_offset).equal?(scope) && call_chain_on?(write.value, call)
        end
        return { ivar: ivar.name } if ivar

        lvar = @target.lvar_writes.find do |write|
          @target.def_at(write.start_offset).equal?(scope) && call_chain_on?(write.value, call)
        end
        return { lvar: lvar.name } if lvar

        {}
      end

      def call_chain_on?(node, target_call)
        current = node
        while current
          return true if current.equal?(target_call)
          break unless current.is_a?(Prism::CallNode)

          current = current.receiver
        end
        false
      end

      def public_action?(definition)
        @target.public_methods.any? { |m| m.equal?(definition) }
      end

      def action_authorized?(action_name, refs, after_offset: nil)
        return true if resource_auth_macro_covers?(action_name)

        cross_method_refs = refs.except(:lvar)

        # Check before_actions that apply to this action.
        if before_callbacks_for_action(action_name).any? { |cb_node| scope_authorizes?(cb_node, cross_method_refs) }
          return true
        end

        action_def = @target.public_methods.find { |m| m.name == action_name }
        return false unless action_def

        scope_authorizes?(action_def, refs, after_offset: after_offset)
      end

      def scope_authorizes?(scope_node, refs, after_offset: nil, visited: [])
        return false if visited.size >= 4

        auth_calls.each do |auth|
          next unless @target.covers?(scope_node, auth.location.start_offset)
          next unless auth.arguments

          return true if node_references_model?(auth.arguments, refs[:model])

          if after_offset.nil? || auth.location.start_offset >= after_offset
            return true if node_references_value?(auth.arguments, refs)
          end
        end

        @target.calls.each do |call|
          next unless call.receiver.nil? && !AUTH_METHODS.include?(call.name)
          next unless @target.covers?(scope_node, call.location.start_offset)
          next if visited.include?(call.name)

          helper = @target.find_method(call.name)
          next unless helper

          helper_refs = refs.except(:lvar)
          if after_offset && call.location.start_offset < after_offset
            helper_refs = { model: refs[:model] }
          end

          return true if scope_authorizes?(helper, helper_refs, visited: visited + [call.name])
        end

        false
      end

      def node_references_value?(node, refs)
        return false unless node

        case node
        when Prism::InstanceVariableReadNode
          return true if refs[:ivar] && node.name == refs[:ivar]
        when Prism::LocalVariableReadNode
          return true if refs[:lvar] && node.name == refs[:lvar]
        when Prism::CallNode
          return true if refs[:method] && node.receiver.nil? && node.name == refs[:method]
        end

        node.compact_child_nodes.any? { |child| node_references_value?(child, refs) }
      end

      def node_references_model?(node, model)
        return false unless node && model

        case node
        when Prism::ConstantReadNode, Prism::ConstantPathNode
          name = constant_name(node)
          return true if name && (name == model || name.end_with?("::#{model}") || model.end_with?("::#{name}"))
        end

        node.compact_child_nodes.any? { |child| node_references_model?(child, model) }
      end

      def enclosing_before_callback_block(call)
        @target.blocks_at(call.location.start_offset).find do |cb_call, _block|
          cb_call && cb_call.receiver.nil? && BEFORE_CALLBACKS.include?(cb_call.name)
        end
      end

      def before_callback_calls
        @before_callback_calls ||= @target.calls.select do |c|
          c.receiver.nil? && BEFORE_CALLBACKS.include?(c.name)
        end
      end

      def skip_callback_calls
        @skip_callback_calls ||= @target.calls.select do |c|
          c.receiver.nil? && SKIP_CALLBACKS.include?(c.name)
        end
      end

      def actions_for_callback_call(cb_call)
        defined_actions = @target.public_methods.map(&:name)
        only = callback_option_actions(cb_call, "only")
        except = callback_option_actions(cb_call, "except")

        if only
          only
        elsif except
          defined_actions - except
        else
          defined_actions
        end
      end

      def actions_for_callback(method_name)
        matching = before_callback_calls.select { |c| callback_method_names(c).include?(method_name) }
        return [] if matching.empty?

        actions = matching.flat_map { |c| actions_for_callback_call(c) }.uniq

        skip_callback_calls.each do |skip|
          next unless callback_method_names(skip).include?(method_name)

          only = callback_option_actions(skip, "only")
          except = callback_option_actions(skip, "except")
          if only
            actions -= only
          elsif except
            actions &= except
          else
            actions = []
          end
        end

        actions
      end

      def before_callbacks_for_action(action_name)
        nodes = []
        before_callback_calls.each do |cb|
          next unless callback_applies_to_action?(cb, action_name)

          if cb.block.is_a?(Prism::BlockNode)
            nodes << cb.block
          end

          callback_method_names(cb).each do |name|
            next if callback_skipped_for_action?(name, action_name)

            method_def = @target.find_method(name)
            nodes << method_def if method_def
          end
        end
        nodes
      end

      def callback_skipped_for_action?(method_name, action_name)
        skip_callback_calls.any? do |skip|
          callback_method_names(skip).include?(method_name) && callback_applies_to_action?(skip, action_name)
        end
      end

      def actions_calling(method_name)
        @target.public_methods.select do |action_def|
          @target.calls.any? do |c|
            c.receiver.nil? && c.name == method_name && @target.covers?(action_def, c.location.start_offset)
          end
        end.map(&:name)
      end

      def resource_auth_macro_covers?(action_name)
        controller_chain.each do |controller|
          skipped = controller.calls.any? do |c|
            c.receiver.nil? && SKIP_RESOURCE_AUTH_MACROS.include?(c.name) && callback_applies_to_action?(c, action_name)
          end
          return false if skipped

          covered = controller.calls.any? do |c|
            c.receiver.nil? && RESOURCE_AUTH_MACROS.include?(c.name) && callback_applies_to_action?(c, action_name)
          end
          return true if covered
        end
        false
      end

      def controller_chain
        @controller_chain ||= begin
          chain = [@target]
          seen = { @target => true }
          current = @target
          while (parent = current.find_parent(@app.controllers)) && !seen[parent]
            chain << parent
            seen[parent] = true
            current = parent
          end
          chain
        end
      end

      def callback_applies_to_action?(call, action_name)
        only = callback_option_actions(call, "only")
        except = callback_option_actions(call, "except")

        if only
          only.include?(action_name)
        elsif except
          !except.include?(action_name)
        else
          true
        end
      end

      def callback_method_names(call)
        args = call.arguments&.arguments
        return [] unless args

        args.filter_map do |arg|
          next if arg.is_a?(Prism::KeywordHashNode) || arg.is_a?(Prism::HashNode)

          symbol_or_string_name(arg)&.to_sym
        end
      end

      def callback_option_actions(call, option_name)
        args = call.arguments&.arguments
        return nil unless args

        hash = args.find { |a| a.is_a?(Prism::KeywordHashNode) || a.is_a?(Prism::HashNode) }
        return nil unless hash

        assoc = hash.elements.find do |el|
          el.is_a?(Prism::AssocNode) && symbol_or_string_name(el.key) == option_name
        end
        return nil unless assoc

        extract_action_names(assoc.value)
      end

      def extract_action_names(node)
        case node
        when Prism::SymbolNode, Prism::StringNode
          [node.unescaped.to_sym]
        when Prism::ArrayNode
          node.elements.filter_map { |el| symbol_or_string_name(el)&.to_sym }
        else
          []
        end
      end

      def symbol_or_string_name(node)
        case node
        when Prism::SymbolNode, Prism::StringNode
          node.unescaped
        end
      end

      def constant_name(node)
        case node
        when Prism::ConstantReadNode then node.name.to_s
        when Prism::ConstantPathNode
          node.full_name.delete_prefix("::")
        end
      rescue Prism::ConstantPathNode::DynamicPartsInConstantPathError
        nil
      end

      def model_constant(node)
        name = constant_name(node)
        return nil unless name
        return nil if NON_MODELS.include?(name)

        if @app.models.any?
          @app.model_index.model_constant?(name) ? name : nil
        else
          name
        end
      end
    end
  end
end

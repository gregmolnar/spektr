module Spektr
  module Targets
    class Base < Prism::Visitor
      IGNORE_DIRECTIVE = /^\s*#\s*spektr:ignore\s+(.+)$/i

      # Nodes that make the code inside them run conditionally (or not at all),
      # so an assignment inside one does not necessarily replace earlier values.
      BRANCH_NODES = [
        Prism::IfNode, Prism::UnlessNode, Prism::CaseNode, Prism::CaseMatchNode,
        Prism::WhileNode, Prism::UntilNode, Prism::ForNode, Prism::BlockNode,
        Prism::LambdaNode, Prism::RescueNode, Prism::EnsureNode, Prism::AndNode,
        Prism::OrNode, Prism::RescueModifierNode
      ].freeze

      # A local or instance variable assignment.
      # kill: the assignment replaces the previous value (as opposed to `||=`, `+=`, ...)
      VariableWrite = Struct.new(:name, :node, :value, :kill) do
        def start_offset = node.location.start_offset
        def end_offset = node.location.end_offset
      end

      attr_accessor :path, :name, :options, :ast, :parent, :parent_modules, :methods, :calls, :interpolated_xstrings, :lvars
      attr_reader :lvar_writes, :ivar_writes, :blocks, :branches, :namespaces,
                  :class_name, :superclass_name, :lexical_scope, :includes, :layout_calls

      def initialize(path, content)
        Spektr.logger.debug "loading #{path}"
        @path = path
        @source_lines = content.lines
        @ast = Prism.parse(source(content), version: "latest")
        return unless @ast
        @name = ""
        @parent = ""
        @parent_modules = []
        @methods = []
        @lvars = []
        @ivars = []
        @calls = []
        @interpolated_xstrings = []
        @lvar_writes = []
        @ivar_writes = []
        @blocks = []
        @branches = []
        @namespaces = []
        @module_stack = []
        @includes = []
        @layout_calls = []
        @ast.value.accept(self)
        @name = @path.split('/').last if @name&.blank?
        @name = @name.prepend("#{@parent_modules.map(&:name).join('::')}::") if @name && @parent_modules.any?
      end

      # The Ruby source to analyse. Templates override this to compile to Ruby first.
      def source(content)
        content
      end

      def ignored_at?(line_number, check)
        return false unless line_number && line_number > 1

        directive = @source_lines[line_number - 2]&.match(IGNORE_DIRECTIVE)
        return false unless directive

        ignored_checks = directive[1].split(/\s+--\s+/, 2).first.split(',').map(&:strip)
        ignored_checks.include?(check.name)
      end

      def method_definitions
        @method_definitions ||= find_methods(node: @ast)
      end

      def public_methods
        @public_methods ||= find_methods(node: @ast, visibility: :public)
      end

      def find_calls(name, receiver = nil)
        if name.is_a? Regexp
          operator = :=~
        else
          operator = :==
        end
        @calls.select do |node|
          if receiver.nil?
            node.name.send(operator, name)
          elsif receiver == false
            node.name.send(operator, name) && node.receiver.nil?
          else
            node_receiver = node.receiver.name if node.receiver.respond_to?(:name)
            if node.receiver.respond_to?(:parent) && node.receiver.parent
              node_receiver = node_receiver.to_s.prepend("#{node.receiver.parent.name}::").to_sym
            end
            node.name.send(operator, name) && node.receiver && receiver == node_receiver
          end
        end
      end

      def find_calls_with_block(name, _receiver = nil)
        find_calls(name).select do |call|
          call.block
        end
      end

      def find_method(name)
        @methods.find{|method| method.name == name }
      end

      # Innermost method definition containing offset, nil at the top level.
      def def_at(offset)
        innermost(@methods, offset)
      end

      # Innermost class, module or singleton class containing offset.
      def namespace_at(offset)
        innermost(@namespaces, offset)
      end

      # Enclosing [call, block] pairs of offset, innermost first.
      def blocks_at(offset)
        @blocks.select { |_call, block| covers?(block, offset) }
               .sort_by { |_call, block| -block.location.start_offset }
      end

      # Full name of the first class defined in the file, or of the innermost
      # module when it defines no class (e.g. a concern).
      def definition_name
        @class_name || @module_name
      end

      def covers?(node, offset)
        node.location.start_offset <= offset && offset < node.location.end_offset
      end

      def find_methods(node:, visibility: :all)
        Spektr::Extractors::Methods.new(visibility:).call(node).result
      end


      def visit_call_node(node)
        if node.receiver.nil? && node.name == :include
          node.arguments&.arguments&.each do |argument|
            name = constant_name(argument)
            @includes << [name, @module_stack.dup] if name
          end
        end
        @layout_calls << node if node.receiver.nil? && node.name == :layout
        @calls << node
        @blocks << [node, node.block] if node.block.is_a?(Prism::BlockNode)
        super
      end

      def visit_lambda_node(node)
        @blocks << [nil, node]
        @branches << node
        super
      end

      def visit_singleton_class_node(node)
        @namespaces << node
        super
      end

      def visit_local_variable_or_write_node(node)
        @lvar_writes << VariableWrite.new(node.name, node, node.value, false)
        super
      end

      def visit_local_variable_and_write_node(node)
        @lvar_writes << VariableWrite.new(node.name, node, node.value, false)
        super
      end

      def visit_local_variable_operator_write_node(node)
        @lvar_writes << VariableWrite.new(node.name, node, node.value, false)
        super
      end

      def visit_instance_variable_or_write_node(node)
        @ivar_writes << VariableWrite.new(node.name, node, node.value, false)
        super
      end

      def visit_instance_variable_and_write_node(node)
        @ivar_writes << VariableWrite.new(node.name, node, node.value, false)
        super
      end

      def visit_instance_variable_operator_write_node(node)
        @ivar_writes << VariableWrite.new(node.name, node, node.value, false)
        super
      end

      # a, b = value
      def visit_multi_write_node(node)
        multi_targets(node).each do |target|
          if target.is_a?(Prism::LocalVariableTargetNode)
            @lvar_writes << VariableWrite.new(target.name, target, node.value, true)
          elsif target.is_a?(Prism::InstanceVariableTargetNode)
            @ivar_writes << VariableWrite.new(target.name, target, node.value, true)
          end
        end
        super
      end

      # for item in collection
      def visit_for_node(node)
        multi_targets(node.index).each do |target|
          @lvar_writes << VariableWrite.new(target.name, target, node.collection, true) if target.is_a?(Prism::LocalVariableTargetNode)
        end
        @branches << node
        super
      end

      # rescue => e
      def visit_rescue_node(node)
        if node.reference.is_a?(Prism::LocalVariableTargetNode)
          @lvar_writes << VariableWrite.new(node.reference.name, node.reference, nil, true)
        end
        @branches << node
        super
      end

      (BRANCH_NODES - [Prism::ForNode, Prism::RescueNode, Prism::LambdaNode]).each do |klass|
        method_name = "visit_#{klass.name.split('::').last.gsub(/(?<!^)([A-Z])/, '_\\1').downcase}"
        define_method(method_name) do |node|
          @branches << node
          super(node)
        end
      end

      def visit_class_node(node)
        @namespaces << node
        @name = node.name.to_s
        case node.superclass
        when Prism::CallNode
          @parent = node.superclass.receiver.name.to_s
        when Prism::ConstantPathNode, Prism::ConstantReadNode
          @parent = node.superclass.name.to_s
          @parent.prepend("#{node.superclass.parent.name}::") if node.superclass.respond_to?(:parent) && node.superclass.parent
          if node.superclass.respond_to?(:parent) && node.superclass.parent.respond_to?(:parent) && node.superclass.parent&.parent
            @parent.prepend("#{node.superclass.parent.parent.name}::")
          end
        end
        if node.is_a?(Prism::ClassNode) && node.constant_path && node.constant_path.respond_to?(:parent) && node.constant_path.parent
          @parent = node.constant_path.parent.name.to_s
        end
        @parent = @parent.prepend("#{@parent_modules.map(&:name).join('::')}::") if @parent_modules.any?
        own_name = constant_name(node.constant_path)
        if @class_name.nil? && own_name
          @class_name = [*@module_stack, own_name].join('::')
          @superclass_name = constant_name(node.superclass)
          @lexical_scope = @module_stack.dup
        end
        with_module(own_name) { super }
      end

      def visit_module_node(node)
        @namespaces << node
        @parent_modules << node.constant_path.parent.name if node.constant_path && node.constant_path.respond_to?(:parent) && node.constant_path.parent
        @parent_modules << node
        own_name = constant_name(node.constant_path)
        with_module(own_name) do
          @module_name = @module_stack.join('::') if own_name
          super
        end
      end

      def visit_def_node(node)
        @methods << node
        super
      end

      def visit_interpolated_x_string_node(node)
        @interpolated_xstrings << node
        super
      end

      def visit_local_variable_write_node(node)
        @lvars << node
        @lvar_writes << VariableWrite.new(node.name, node, node.value, true)
        super
      end

      def visit_instance_variable_write_node(node)
        @ivars << node
        @ivar_writes << VariableWrite.new(node.name, node, node.value, true)
        super
      end

      private

      def with_module(name)
        @module_stack.push(name) if name
        yield
      ensure
        @module_stack.pop if name
      end

      def constant_name(node)
        return unless node.is_a?(Prism::ConstantReadNode) || node.is_a?(Prism::ConstantPathNode)

        node.full_name.delete_prefix('::')
      rescue Prism::ConstantPathNode::DynamicPartsInConstantPathError
        nil
      end

      def innermost(nodes, offset)
        nodes.select { |node| covers?(node, offset) }.max_by { |node| node.location.start_offset }
      end

      def multi_targets(node)
        case node
        when Prism::MultiWriteNode, Prism::MultiTargetNode
          [*node.lefts, node.rest, *node.rights].compact.flat_map { |target| multi_targets(target) }
        when Prism::SplatNode
          multi_targets(node.expression)
        when nil
          []
        else
          [node]
        end
      end
    end
  end
end

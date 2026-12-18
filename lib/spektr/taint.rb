module Spektr
  # Decides whether an expression can carry user input.
  #
  # Sources are `params`, `cookies` and `request`. Values are followed through:
  #
  # * local variables, scoped to their method and resolved by position: an
  #   unconditional reassignment replaces the earlier value, a conditional one
  #   (inside if/case/loops/blocks/...) adds to it
  # * block parameters (`params[:ids].each { |id| ... }`)
  # * instance variables within a class and from its parents and concerns, and
  #   into the views rendered by controller actions and mailers (see RenderGraph)
  # * partial locals, also through `local_assigns`
  # * ViewComponent templates: instance variables and methods of the component,
  #   whose arguments come from `XComponent.new(...)` call sites
  # * method parameters, by looking at the call sites of the method across the app
  # * return values of methods called without a receiver in the same file
  #
  # Calls that cannot return attacker controlled strings (`to_i`, predicates,
  # record lookups, route helpers, ...) stop the propagation. Arguments of other
  # calls flow into the result for helpers and module functions, but for methods
  # on an object only when they build strings or collections (`+`, `merge`, ...).
  class Taint
    SOURCES = %i[params cookies request].freeze

    # Methods whose return value cannot carry an attacker controlled string.
    SAFE_METHODS = %i[
      to_i to_f to_r to_c to_d size length count bytesize hash object_id class id
      == != < > <= >= <=> === ! =~ !~
    ].freeze

    # Kernel functions that convert their argument to a number or fail.
    SAFE_FUNCTIONS = %i[Integer Float Rational Complex].freeze

    # ActiveRecord methods quoting or binding values into SQL. Their result still
    # contains the input, but only ever ends up in SQL in practice.
    # sanitize_sql_like only escapes wildcards, so it is not one of them.
    SQL_SANITIZERS = %i[
      sanitize_sql sanitize_sql_array sanitize_sql_for_conditions sanitize_sql_for_assignment
      sanitize_sql_for_order sanitize_sql_hash_for_assignment
      quote_string quote_column_name quote_table_name quote_table_name_for_assignment
    ].freeze
    CONNECTIONS = %i[connection lease_connection].freeze

    # Route helpers (`post_path(params[:id])`) escape their arguments.
    ROUTE_HELPER = /_(path|url)\z/

    # Methods that look records up or build queries: their result is a record or
    # relation, not the (user supplied) arguments. Unsafe arguments to them are
    # reported by the checks for those calls (e.g. SQL injection).
    QUERY_METHODS = %i[
      find find_by find_by! find_sole_by find_or_create_by find_or_create_by! find_or_initialize_by
      create_or_find_by create_or_find_by! find_each find_in_batches in_batches where not rewhere
      order reorder limit offset page per includes preload eager_load joins left_joins
      left_outer_joins group having select reselect distinct pluck pick ids first last take sole
      exists? count sum minimum maximum average calculate none all unscoped scoping lock
      authorize policy_scope
    ].freeze

    # Methods whose result is made of their block's values. Block parameters
    # carry the receiver's taint, so map { |x| x } stays tainted.
    MAPPING_METHODS = %i[map collect flat_map collect_concat filter_map sum to_h].freeze

    # Methods on an object whose result contains their arguments.
    PROPAGATING_METHODS = %i[
      + << concat prepend insert % * format sprintf gsub gsub! sub sub! tr replace join
      merge merge! reverse_merge reverse_merge! with_defaults update deep_merge push append unshift
      zip union fetch dig values_at
    ].freeze

    # How many method calls deep values are followed through parameters.
    MAX_CALL_DEPTH = 5

    def initialize(app)
      @app = app
      @cache = {}
      @in_progress = {}
      @call_depth = 0
    end

    def tainted?(node, target)
      return false if node.nil? || target.nil?

      key = [target.object_id, node.object_id]
      return @cache[key] if @cache.key?(key)
      # recursion (e.g. a recursive method): assume clean for this path
      return false if @in_progress[key]

      begin
        @in_progress[key] = true
        @cache[key] = !!evaluate(node, target)
      ensure
        @in_progress.delete(key)
      end
    end

    # Assignments ([write, target] pairs) to the instance variable read by node
    # that the code in target can see.
    def ivar_assignments(node, target)
      ivar_writes(node.name, node.location.start_offset, target)
    end

    private

    def evaluate(node, target)
      case node
      when Prism::CallNode
        call_tainted?(node, target)
      when Prism::LocalVariableReadNode
        local_tainted?(node.name, node.location.start_offset, target)
      when Prism::ItLocalVariableReadNode
        local_tainted?(:it, node.location.start_offset, target)
      when Prism::InstanceVariableReadNode
        ivar_tainted?(node.name, node.location.start_offset, target)
      when Prism::LocalVariableWriteNode, Prism::LocalVariableOrWriteNode, Prism::LocalVariableAndWriteNode,
           Prism::LocalVariableOperatorWriteNode, Prism::InstanceVariableWriteNode, Prism::InstanceVariableOrWriteNode,
           Prism::InstanceVariableAndWriteNode, Prism::InstanceVariableOperatorWriteNode, Prism::MultiWriteNode,
           Prism::ImplicitNode
        tainted?(node.value, target)
      when Prism::InterpolatedStringNode, Prism::InterpolatedXStringNode, Prism::InterpolatedSymbolNode,
           Prism::InterpolatedRegularExpressionNode, Prism::InterpolatedMatchLastLineNode
        node.parts.any? { |part| tainted?(part, target) }
      when Prism::EmbeddedStatementsNode, Prism::ElseNode, Prism::WhenNode, Prism::InNode, Prism::EnsureNode
        tainted?(node.statements, target)
      when Prism::EmbeddedVariableNode
        tainted?(node.variable, target)
      when Prism::StatementsNode
        # the value of a sequence of statements is its last one
        tainted?(node.body.last, target)
      when Prism::ParenthesesNode
        tainted?(node.body, target)
      when Prism::BeginNode
        [node.statements, node.rescue_clause, node.else_clause].any? { |part| tainted?(part, target) }
      when Prism::RescueNode
        tainted?(node.statements, target) || tainted?(node.subsequent, target)
      when Prism::IfNode
        tainted?(node.statements, target) || tainted?(node.subsequent, target)
      when Prism::UnlessNode
        tainted?(node.statements, target) || tainted?(node.else_clause, target)
      when Prism::CaseNode, Prism::CaseMatchNode
        node.conditions.any? { |condition| tainted?(condition, target) } || tainted?(node.else_clause, target)
      when Prism::AndNode, Prism::OrNode
        tainted?(node.left, target) || tainted?(node.right, target)
      when Prism::RescueModifierNode
        tainted?(node.expression, target) || tainted?(node.rescue_expression, target)
      when Prism::ArrayNode, Prism::HashNode, Prism::KeywordHashNode
        node.elements.any? { |element| tainted?(element, target) }
      when Prism::ArgumentsNode
        node.arguments.any? { |argument| tainted?(argument, target) }
      when Prism::AssocNode
        tainted?(node.key, target) || tainted?(node.value, target)
      when Prism::AssocSplatNode
        tainted?(node.value, target)
      when Prism::BlockArgumentNode
        tainted?(node.expression, target)
      when Prism::SplatNode
        tainted?(node.expression, target)
      when Prism::RangeNode, Prism::FlipFlopNode
        tainted?(node.left, target) || tainted?(node.right, target)
      else
        false
      end
    end

    # Whether the call itself produces tainted data.
    def source_call?(node, _target)
      SOURCES.include?(node.name)
    end

    def call_tainted?(node, target)
      if (locals = partial_locals(node, target))
        return true if locals.any? { |local| tainted?(local.value, local.target) }

        # local_assigns.fetch(:title, default)
        return local_assigns_key(node) && node.name == :fetch && tainted?(node.arguments.arguments[1], target)
      end
      if (method = component_method(node, target))
        return returns_tainted?(*method) if method.first.is_a?(Prism::DefNode)

        # attr_reader :title
        return ivar_tainted?(:"@#{node.name}", 0, method.last)
      end
      return mailer_params_tainted?(target) if mailer_params?(node, target)
      return true if source_call?(node, target)
      return false if safe_call?(node) || constant_lookup?(node)
      if (method = app_method(node))
        return method == :object ? false : returns_tainted?(*method)
      end
      # map { |item| Record.create!(item) }: the block's values, not the receiver's
      if MAPPING_METHODS.include?(node.name) && node.block.is_a?(Prism::BlockNode)
        return node.block.body ? tainted?(node.block.body, target) : false
      end
      return true if tainted?(node.receiver, target)
      return true if arguments_propagate?(node) && tainted?(node.arguments, target)
      return true if node.block.is_a?(Prism::BlockArgumentNode) && tainted?(node.block.expression, target)

      if node.receiver.nil? && (definition = target.find_method(node.name))
        return returns_tainted?(definition, target)
      end

      false
    end

    def safe_call?(node)
      SAFE_METHODS.include?(node.name) || SQL_SANITIZERS.include?(node.name) || sql_quote?(node) ||
        node.name.end_with?('?') ||
        (node.receiver.nil? && (SAFE_FUNCTIONS.include?(node.name) || node.name.match?(ROUTE_HELPER)))
    end

    # TYPES[params[:type]] or TYPES.fetch(params[:type]): values of a constant
    # collection, whatever the key. The block of fetch gives the default.
    def constant_lookup?(node)
      %i[[] fetch dig values_at].include?(node.name) &&
        (node.receiver.is_a?(Prism::ConstantReadNode) || node.receiver.is_a?(Prism::ConstantPathNode)) &&
        !(node.name == :fetch && node.arguments&.arguments&.size.to_i > 1)
    end

    # quote(value) in a model or connection.quote(value); other objects may
    # have an unrelated quote method.
    def sql_quote?(node)
      node.name == :quote &&
        (node.receiver.nil? || (node.receiver.is_a?(Prism::CallNode) && CONNECTIONS.include?(node.receiver.name)))
    end

    # Whether the arguments of a call flow into its result.
    def arguments_propagate?(node)
      return false unless node.arguments
      return false if QUERY_METHODS.include?(node.name)

      case node.receiver
      when nil
        # helpers and Kernel functions (`format`, `url_for`, ...)
        true
      when Prism::ConstantReadNode, Prism::ConstantPathNode
        # module functions such as CGI.unescape or Base64.decode64 transform their
        # input, app models return records
        !model_constant?(node.receiver) || PROPAGATING_METHODS.include?(node.name)
      else
        PROPAGATING_METHODS.include?(node.name)
      end
    end

    def model_constant?(node)
      name = node.full_name
      @model_names ||= @app.models.flat_map { |model| [model.definition_name, model.name].compact.map(&:to_s) }.uniq
      @model_names.any? { |model| model == name || model.split('::').last == name.split('::').last }
    rescue Prism::ConstantPathNode::DynamicPartsInConstantPathError
      false
    end

    # Calls to classes defined in the app are followed into their code instead
    # of assuming arguments flow into the result:
    #
    #   AppClass.new(...)            :object, its arguments reach the methods
    #                                through `initialize` (see call_sites)
    #   AppClass.call(...)           [definition of self.call, target]
    #   AppClass.new(...).run        [definition of run, target]
    #
    # nil for anything else, including methods not found in the class.
    def app_method(node)
      graph = @app.render_graph
      receiver = node.receiver
      if constant?(receiver) && (klass = graph.class_named(constant_full_name(receiver)))
        return :object if node.name == :new

        definition = klass.methods.find { |each| each.name == node.name && each.receiver.is_a?(Prism::SelfNode) }
        return [definition, klass] if definition
      elsif receiver.is_a?(Prism::CallNode) && receiver.name == :new && constant?(receiver.receiver) &&
            (klass = graph.class_named(constant_full_name(receiver.receiver)))
        definition = klass.methods.find { |each| each.name == node.name && each.receiver.nil? }
        return [definition, klass] if definition
      end
      nil
    end

    def constant?(node)
      node.is_a?(Prism::ConstantReadNode) || node.is_a?(Prism::ConstantPathNode)
    end

    def constant_full_name(node)
      node.full_name
    rescue Prism::ConstantPathNode::DynamicPartsInConstantPathError
      nil
    end

    # The value of a method is its last expression or any explicit `return`.
    def returns_tainted?(definition, target)
      return false unless definition.body

      tainted?(definition.body, target) ||
        descendants(definition.body, Prism::ReturnNode).any? { |ret| tainted?(ret.arguments, target) }
    end

    # Bindings of a local variable visible at offset, newest first: assignments in
    # the same method plus block and method parameters.
    def local_tainted?(name, offset, target)
      scope = target.def_at(offset)
      bindings = local_writes(name, offset, scope, target) + parameter_bindings(name, offset, scope, target)

      bindings.sort_by { |binding| -binding[:offset] }.each do |binding|
        return true if binding[:tainted].call
        # an assignment that always runs before the read hides older values
        return false if binding[:kill] && unconditional?(binding[:node], offset, scope, target)
      end
      false
    end

    def local_writes(name, offset, scope, target)
      target.lvar_writes.filter_map do |write|
        next unless write.name == name && write.end_offset <= offset
        next unless target.def_at(write.start_offset).equal?(scope)

        { offset: write.start_offset, node: write.node, kill: write.kill, tainted: -> { tainted?(write.value, target) } }
      end
    end

    def parameter_bindings(name, offset, scope, target)
      bindings = target.blocks_at(offset).filter_map do |call, block|
        next unless scope.nil? || scope.location.start_offset < block.location.start_offset
        next unless block_parameter_names(block).include?(name)

        tainted = -> { call && (tainted?(call.receiver, target) || tainted?(call.arguments, target)) }
        { offset: block.location.start_offset, node: block, kill: true, tainted: tainted }
      end

      if scope && (parameter = find_parameter(scope.parameters, name))
        bindings << {
          offset: scope.location.start_offset, node: scope, kill: true,
          tainted: -> { parameter_tainted?(scope, parameter, target) }
        }
      end
      bindings
    end

    # Whether the assignment runs every time the code at offset runs, i.e. it is
    # not inside a conditional or a block that does not also contain offset.
    def unconditional?(write_node, offset, scope, target)
      start = write_node.location.start_offset
      target.branches.none? do |branch|
        target.covers?(branch, start) && !target.covers?(branch, offset) &&
          (scope.nil? || target.covers?(scope, branch.location.start_offset))
      end
    end

    def ivar_tainted?(name, offset, target)
      ivar_writes(name, offset, target).any? { |write, write_target| tainted?(write.value, write_target) }
    end

    # Assignments to an instance variable that code in target can see.
    def ivar_writes(name, offset, target)
      graph = @app.render_graph
      if target.respond_to?(:view_path)
        # assigned by the actions/mailer methods rendering the view, or in the
        # view and the views rendering it as a partial
        graph.contexts(target).flat_map { |context| graph.ivar_writes(context, name) } +
          [target, *graph.renderer_views(target)].flat_map { |view| own_ivar_writes(name, view) }
      elsif graph.renderer_class?(target) && (definition = target.def_at(offset)) && graph.action?(target, definition)
        # in a controller action: that action, callbacks and inherited methods
        graph.ivar_writes(RenderGraph::Context.new(target, definition), name)
      else
        own_ivar_writes(name, target) +
          (graph.ancestors(target) + graph.concerns(target)).flat_map { |parent| own_ivar_writes(name, parent) }
      end
    end

    def own_ivar_writes(name, target)
      target.ivar_writes.select { |write| write.name == name }.map { |write| [write, target] }
    end

    # Locals of a partial (`item` in `render "row", item: x`), nil when node is
    # not one.
    def partial_locals(node, target)
      return unless target.is_a?(Targets::View)

      if (key = local_assigns_key(node))
        # local_assigns[:title]: no locals passed means nil
        return @app.render_graph.locals(target, key)
      end
      return unless node.receiver.nil? && node.arguments.nil? && node.block.nil?

      locals = @app.render_graph.locals(target, node.name)
      locals if locals.any?
    end

    # :title for local_assigns[:title], local_assigns.fetch(:title, ...) and
    # local_assigns.dig(:title, ...).
    def local_assigns_key(node)
      return unless %i[[] fetch dig].include?(node.name)

      receiver = node.receiver
      return unless receiver.is_a?(Prism::CallNode) && receiver.name == :local_assigns && receiver.receiver.nil?

      key = node.arguments&.arguments&.first
      key.unescaped.to_sym if key.is_a?(Prism::SymbolNode) || key.is_a?(Prism::StringNode)
    end

    # The method a receiver-less call in a ViewComponent template calls, as
    # [definition, target]; an attr_reader gives [call, target].
    def component_method(node, target)
      return unless target.is_a?(Targets::View) && node.receiver.nil?

      graph = @app.render_graph
      klass = graph.component(target)
      return unless klass

      graph.find_method(klass, node.name) || attr_reader(klass, node.name)
    end

    def attr_reader(klass, name)
      [klass, *@app.render_graph.ancestors(klass)].each do |each_class|
        each_class.find_calls(:attr_reader).each do |call|
          next unless call.receiver.nil?
          return [call, each_class] if call.arguments&.arguments&.any? { |argument| argument.is_a?(Prism::SymbolNode) && argument.unescaped.to_sym == name }
        end
      end
      nil
    end

    # In mailers `params` are the arguments of `Mailer.with(...)`.
    def mailer_params?(node, target)
      node.name == :params && node.receiver.nil? && !target.is_a?(Targets::View) && @app.render_graph.mailer?(target)
    end

    def mailer_params_tainted?(target)
      class_name = target.definition_name.to_s.split('::').last
      calls_named(:with, target).any? do |call, call_target|
        constant_named?(call.receiver, class_name) && tainted?(call.arguments, call_target)
      end
    end

    def parameter_tainted?(definition, parameter, target)
      return false if @call_depth >= MAX_CALL_DEPTH

      begin
        @call_depth += 1
        call_sites(definition, target).any? do |call, call_target|
          argument_tainted?(call, call_target, definition, parameter, target)
        end
      ensure
        @call_depth -= 1
      end
    end

    def argument_tainted?(call, call_target, definition, parameter, target)
      arguments = call.arguments&.arguments || []
      keywords = arguments.last.is_a?(Prism::KeywordHashNode) ? arguments.last : nil
      positional = arguments.reject { |argument| argument.equal?(keywords) || argument.is_a?(Prism::BlockArgumentNode) }
      # with a splat we cannot tell positions apart
      return true if positional.any? { |argument| argument.is_a?(Prism::SplatNode) && tainted?(argument, call_target) }

      parameters = definition.parameters
      case parameter
      when Prism::RequiredParameterNode, Prism::OptionalParameterNode
        index = positional_parameters(parameters).index(parameter)
        index = positional.size - parameters.posts.size + parameters.posts.index(parameter) if parameters.posts.include?(parameter)
        if (argument = positional[index])
          tainted?(argument, call_target)
        elsif parameter.is_a?(Prism::OptionalParameterNode)
          tainted?(parameter.value, target)
        end
      when Prism::RestParameterNode
        start = positional_parameters(parameters).size
        positional[start...(positional.size - parameters.posts.size)]&.any? { |argument| tainted?(argument, call_target) }
      when Prism::RequiredKeywordParameterNode, Prism::OptionalKeywordParameterNode
        element = keywords&.elements&.find do |assoc|
          assoc.is_a?(Prism::AssocNode) && assoc.key.is_a?(Prism::SymbolNode) && assoc.key.unescaped.to_sym == parameter.name
        end
        return tainted?(element.value, call_target) if element
        return true if keywords&.elements&.any? { |assoc| assoc.is_a?(Prism::AssocSplatNode) && tainted?(assoc, call_target) }

        parameter.is_a?(Prism::OptionalKeywordParameterNode) && tainted?(parameter.value, target)
      when Prism::KeywordRestParameterNode
        tainted?(keywords, call_target)
      else
        false
      end
    end

    def positional_parameters(parameters)
      parameters.requireds + parameters.optionals
    end

    def find_parameter(parameters, name)
      return unless parameters

      [*parameters.requireds, *parameters.optionals, parameters.rest, *parameters.posts,
       *parameters.keywords, parameters.keyword_rest].compact.find do |parameter|
        parameter.respond_to?(:name) && parameter.name == name
      end
    end

    def block_parameter_names(block)
      case (parameters = block.parameters)
      when Prism::BlockParametersNode
        names = []
        if (inner = parameters.parameters)
          [*inner.requireds, *inner.optionals, inner.rest, *inner.posts, *inner.keywords, inner.keyword_rest, inner.block].compact.each do |parameter|
            names.concat(parameter_names(parameter))
          end
        end
        names
      when Prism::NumberedParametersNode
        (1..parameters.maximum).map { |i| :"_#{i}" }
      when Prism::ItParametersNode
        [:it]
      else
        []
      end
    end

    def parameter_names(parameter)
      if parameter.is_a?(Prism::MultiTargetNode)
        [*parameter.lefts, parameter.rest, *parameter.rights].compact.flat_map { |inner| parameter_names(inner) }
      elsif parameter.is_a?(Prism::SplatNode)
        parameter_names(parameter.expression)
      elsif parameter.respond_to?(:name) && parameter.name
        [parameter.name]
      else
        []
      end
    end

    # Calls that may invoke definition, as [call, target] pairs:
    #
    # * initialize: `Klass.new(...)`, or `new(...)` from a class method
    # * class methods: `Klass.method(...)`, or calls without a receiver from the same file
    # * instance methods of a module (helpers, concerns): calls without a receiver anywhere
    # * instance methods of a class: calls without a receiver from the same file or a
    #   subclass, and `Klass.new(...).method(...)`
    # * mailer methods: `Mailer.method(...)` and `Mailer.with(...).method(...)`
    def call_sites(definition, target)
      namespace = target.namespace_at(definition.location.start_offset)
      class_name = namespace_name(namespace)
      singleton = definition.receiver.is_a?(Prism::SelfNode) || namespace.is_a?(Prism::SingletonClassNode)
      mailer = !singleton && @app.render_graph.mailer?(target)

      if definition.name == :initialize
        return calls_named(:new, target).select do |call, call_target|
          constant_named?(call.receiver, class_name) ||
            # `new(...)` / `self.new(...)` from a class method of the same class
            (call_target.equal?(target) && (call.receiver.nil? || call.receiver.is_a?(Prism::SelfNode)) &&
              target.namespace_at(call.location.start_offset).equal?(namespace))
        end
      end

      calls_named(definition.name, target).select do |call, call_target|
        if call.receiver.nil?
          if namespace.is_a?(Prism::ModuleNode)
            true
          else
            call_target.equal?(target) || (class_name && call_target.parent.to_s.split('::').last == class_name)
          end
        elsif singleton
          constant_named?(call.receiver, class_name)
        elsif call.receiver.is_a?(Prism::CallNode) && call.receiver.name == :new
          constant_named?(call.receiver.receiver, class_name)
        elsif mailer
          # Mailer.welcome(user) / Mailer.with(...).welcome(user)
          constant_named?(call.receiver, class_name) ||
            (call.receiver.is_a?(Prism::CallNode) && call.receiver.name == :with && constant_named?(call.receiver.receiver, class_name))
        else
          false
        end
      end
    end

    def namespace_name(namespace)
      case namespace
      when Prism::ClassNode, Prism::ModuleNode
        namespace.constant_path.full_name.split('::').last
      when Prism::SingletonClassNode
        nil
      end
    rescue Prism::ConstantPathNode::DynamicPartsInConstantPathError
      nil
    end

    def constant_named?(node, name)
      return false unless name

      case node
      when Prism::ConstantReadNode, Prism::ConstantPathNode
        node.full_name.split('::').last == name
      else
        false
      end
    rescue Prism::ConstantPathNode::DynamicPartsInConstantPathError
      false
    end

    def calls_named(name, target)
      @calls_by_name ||= all_targets.each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |each_target, index|
        each_target.calls.each { |call| index[call.name] << [call, each_target] }
      end
      sites = @calls_by_name[name]
      # the target being checked is not always part of the app (e.g. in tests)
      sites += target.calls.select { |call| call.name == name }.map { |call| [call, target] } unless all_targets.include?(target)
      sites
    end

    def all_targets
      @all_targets ||= @app.respond_to?(:targets) ? @app.targets : []
    end

    def descendants(node, type, found = [])
      node.compact_child_nodes.each do |child|
        next if child.is_a?(Prism::DefNode)

        found << child if child.is_a?(type)
        descendants(child, type, found)
      end
      found
    end
  end
end

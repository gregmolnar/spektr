module Spektr
  class Checks::Base
    attr_accessor :name, :type

    def initialize(app, target)
      @app = app
      @target = target
      @targets = []
    end

    def run
      ::Spektr.logger.debug "Running #{self.class.name} on #{@target.path}"
      target_affected? && should_run?
    end

    def target_affected?
      @targets.include?(@target.class.name)
    end

    def should_run?
      if version_affected && @app.rails_version
        version_affected > @app.rails_version
      else
        true
      end
    end

    def warn!(target, check, location, message, confidence = :high)
      full_path = target.is_a?(String) ? target : target.path
      path = full_path.delete_prefix(@app.root)
      return if target.respond_to?(:ignored_at?) && target.ignored_at?(location&.start_line, check)
      return if dupe?(path, location, message)

      @app.warnings << Warning.new(path, full_path, check, location, message, confidence)
    end

    def dupe?(path, location, message)
      @app.warnings.find do |w|
        w.path == path &&
          (w.location.nil? || w.location&.start_line == location&.start_line) &&
          w.message == message
      end
    end

    def version_affected; end

    # Whether node can carry user input. See Spektr::Taint.
    def user_input?(node)
      @app.taint.tainted?(node, @target)
    end

    # Whether node can carry a value loaded from the database. See Spektr::ModelTaint.
    def model_attribute?(node)
      @app.model_taint.tainted?(node, @target)
    end

    # Where a value comes from with regards to strong parameters:
    #
    #   :unpermitted  `params`, `params[:post]`, `params.require(:post)`, ...
    #   :permitted    the same after `permit`, `permit!` or `expect`
    #   nil           not from params
    #
    # Local variables and helper methods without arguments (`post_params`) are
    # followed to their value.
    def params_state(node, depth = 0)
      return if node.nil? || depth > 8

      case node
      when Prism::CallNode
        if node.name == :params && node.receiver.nil?
          :unpermitted
        elsif node.receiver
          state = params_state(node.receiver, depth + 1)
          state && (%i[permit permit! expect].include?(node.name) ? :permitted : state)
        elsif node.arguments.nil? && (definition = @target.find_method(node.name))
          params_state(last_expression(definition.body), depth + 1)
        end
      when Prism::LocalVariableReadNode
        params_state(latest_assignment(node)&.value, depth + 1)
      when Prism::ParenthesesNode, Prism::StatementsNode, Prism::BeginNode
        params_state(last_expression(node), depth + 1)
      end
    end

    # The value a local variable has at the read: its latest assignment in the
    # same method.
    def latest_assignment(read, target = @target)
      offset = read.location.start_offset
      scope = target.def_at(offset)
      target.lvar_writes.select do |write|
        write.name == read.name && write.end_offset <= offset && target.def_at(write.start_offset).equal?(scope)
      end.max_by(&:start_offset)
    end

    # Methods returning a single record when called on a model or relation.
    RECORD_LOOKUPS = %i[
      find find_by find_by! find_sole_by first first! last last! take take! sole
      find_or_create_by find_or_create_by! find_or_initialize_by create_or_find_by create_or_find_by!
      new create create! build
    ].freeze

    # Whether node is a record of the app's models, a relation of them or a
    # polymorphic array (`[:admin, @post]`), all of which `url_for` turns into
    # a route. Variables are followed to their assignments; names of models and
    # associations (`@post`, `comment.author`) are used when there are none.
    def record?(node, target = @target, depth = 0)
      return false if node.nil? || depth > 6

      index = @app.model_index
      case node
      when Prism::CallNode
        record_call?(node, target, depth)
      when Prism::InstanceVariableReadNode
        writes = @app.taint.ivar_assignments(node, target)
        return index.record_name?(node.name) if writes.empty?

        writes.all? { |write, write_target| record?(write.value, write_target, depth + 1) }
      when Prism::LocalVariableReadNode
        if (write = latest_assignment(node, target))
          record?(write.value, target, depth + 1)
        elsif (call = yielding_call(node, target))&.receiver
          # each/map over records yields records
          index.record_name?(node.name) || record?(call.receiver, target, depth + 1)
        else
          index.record_name?(node.name)
        end
      when Prism::ConstantReadNode, Prism::ConstantPathNode
        index.model_constant?(node.slice)
      when Prism::ArrayNode
        node.elements.any? && node.elements.all? do |element|
          element.is_a?(Prism::SymbolNode) || record?(element, target, depth + 1)
        end
      when Prism::ParenthesesNode, Prism::StatementsNode
        record?(last_expression(node), target, depth + 1)
      when Prism::IfNode
        record?(node.statements, target, depth + 1) && record?(node.subsequent&.statements, target, depth + 1)
      when Prism::OrNode
        record?(node.left, target, depth + 1) && record?(node.right, target, depth + 1)
      when Prism::BeginNode
        # begin ... rescue: every way out returns a record (or nothing)
        rescues = []
        clause = node.rescue_clause
        while clause
          rescues << clause.statements
          clause = clause.subsequent
        end
        record?(node.statements, target, depth + 1) &&
          rescues.compact.all? { |statements| last_expression(statements).is_a?(Prism::NilNode) || record?(statements, target, depth + 1) }
      else
        false
      end
    end

    # ActiveRecord finders called with arguments and without a block
    # (Enumerable#find takes a block) return a record whatever the receiver is.
    FINDERS = %i[find find_by find_by! find_sole_by].freeze

    def finder?(node)
      node.arguments && !node.block && (FINDERS.include?(node.name) || node.name.to_s.start_with?('find_by_'))
    end

    def lookup?(name)
      RECORD_LOOKUPS.include?(name) || Taint::QUERY_METHODS.include?(name) || name.to_s.start_with?('find_by_')
    end

    # A call chain starting at a model class: Post.friendly, Post.where(...).order(...)
    def model_rooted?(node)
      node = node.receiver while node.is_a?(Prism::CallNode) && node.receiver
      (node.is_a?(Prism::ConstantReadNode) || node.is_a?(Prism::ConstantPathNode)) && @app.model_index.model_constant?(node.slice)
    end

    # The call whose block declares the local variable read by node as a parameter.
    def yielding_call(node, target)
      target.blocks_at(node.location.start_offset).each do |call, block|
        parameters = block.parameters
        names = if parameters.is_a?(Prism::BlockParametersNode) && parameters.parameters
                  parameters.parameters.requireds.filter_map { |parameter| parameter.respond_to?(:name) && parameter.name }
                elsif parameters.is_a?(Prism::ItParametersNode)
                  [:it]
                else
                  []
                end
        return call if names.include?(node.name)
      end
      nil
    end

    def record_call?(node, target, depth)
      index = @app.model_index
      receiver = node.receiver
      if receiver.nil?
        return record?(node.arguments.arguments.first, target, depth + 1) if node.name == :url_for && node.arguments
        return false if node.arguments

        locals = target.is_a?(Targets::View) ? @app.render_graph.locals(target, node.name) : []
        return locals.all? { |local| record?(local.value, local.target, depth + 1) } if locals.any?

        definition = target.find_method(node.name)
        return record?(last_expression(definition.body), target, depth + 1) if definition&.body

        index.record_name?(node.name)
      elsif finder?(node)
        # klass.find(id), params[:type].constantize.find_by(slug: ...)
        true
      elsif lookup?(node.name)
        # Post.friendly.find(...), post.comments.first
        model_rooted?(receiver) || record?(receiver, target, depth + 1)
      else
        # post.author, post.comments, post.cover_image
        node.arguments.nil? && index.association_names.include?(node.name.to_s)
      end
    end

    # Resolves a local variable or helper method without arguments to the
    # expression it holds; anything else is returned as is.
    def resolve_value(node, depth = 0)
      return node if depth > 8

      case node
      when Prism::LocalVariableReadNode
        write = latest_assignment(node)
        write&.value ? resolve_value(write.value, depth + 1) : node
      when Prism::CallNode
        definition = @target.find_method(node.name) if node.receiver.nil? && node.arguments.nil?
        definition&.body ? resolve_value(last_expression(definition.body), depth + 1) : node
      when Prism::ParenthesesNode
        resolve_value(last_expression(node), depth + 1)
      else
        node
      end
    end

    # Whether value was checked against a list before call in the same method:
    #   return unless PAGES.include?(params[:page])
    #   if PAGES.include?(params[:page]) ... end
    #   params[:page].in?(PAGES)
    #   @page = id after such a check, in a before_action
    def allowlisted?(value, call, target = @target, depth = 0)
      if value.is_a?(Prism::InstanceVariableReadNode) && depth.zero?
        writes = @app.taint.ivar_assignments(value, target)
        return writes.any? && writes.all? do |write, write_target|
          !@app.taint.tainted?(write.value, write_target) || allowlisted?(write.value, write.node, write_target, depth + 1)
        end
      end

      definition = target.def_at(call.location.start_offset)
      return false unless definition

      checked = value.slice
      guards = []
      walk = lambda do |node|
        guards << node if node.is_a?(Prism::IfNode) || node.is_a?(Prism::UnlessNode)
        node.compact_child_nodes.each(&walk)
      end
      walk.call(definition)
      guards.any? do |guard|
        next false unless allowlist_check?(guard.predicate, checked)

        if guard.location.start_offset > call.location.start_offset
          false
        elsif covers_node?(guard.statements, call)
          # if PAGES.include?(x) then ...call... end
          guard.is_a?(Prism::IfNode)
        else
          # return/raise unless PAGES.include?(x), before the call
          guard.is_a?(Prism::UnlessNode) && guard.location.end_offset <= call.location.start_offset &&
            exits?(guard.statements)
        end
      end
    end

    def allowlist_check?(node, checked)
      node = node.body.last if node.is_a?(Prism::ParenthesesNode) && node.body.respond_to?(:body)
      case node
      when Prism::AndNode
        allowlist_check?(node.left, checked) || allowlist_check?(node.right, checked)
      when Prism::CallNode
        argument = node.arguments&.arguments&.first
        (%i[include? key? has_key? member?].include?(node.name) && argument&.slice == checked) ||
          (node.name == :in? && node.receiver&.slice == checked)
      else
        false
      end
    end

    def covers_node?(container, node)
      container && container.location.start_offset <= node.location.start_offset &&
        node.location.end_offset <= container.location.end_offset
    end

    def exits?(statements)
      last = last_expression(statements)
      # head :not_found and return
      last = last.right while last.is_a?(Prism::AndNode) || last.is_a?(Prism::OrNode)
      last.is_a?(Prism::ReturnNode) || last.is_a?(Prism::NextNode) ||
        (last.is_a?(Prism::CallNode) && %i[raise fail head redirect_to render].include?(last.name) && last.receiver.nil?)
    end

    def last_expression(node)
      case node
      when Prism::StatementsNode then last_expression(node.body.last)
      when Prism::ParenthesesNode then last_expression(node.body)
      when Prism::BeginNode then last_expression(node.statements)
      else node
      end
    end

    def app_version_between?(a, b)
      version_between?(a, b, @app.rails_version)
    end

    def version_between?(a, b, version)
      # an unknown version is not in any range
      return false if version.nil?

      version = Gem::Version.new(version) unless version.is_a? Gem::Version
      version >= Gem::Version.new(a) && version <= Gem::Version.new(b)
    end

    def receivers_for(node)
      receivers = []
      receiver = node.receiver
      while receiver
        receivers <<  receiver.name
        receiver = receiver.respond_to?(:receiver) ? receiver.receiver : false
      end
      receivers
    end

    def full_receiver(node)
      parents = []
      parent = node.receiver.parent if node.receiver.respond_to?(:parent)
      while parent
        parents <<  parent.name
        parent = parent.respond_to?(:parent) ? parent.parent : false
      end
      parents.reverse.concat(receivers_for(node).reverse).join(".")
    end
  end
end

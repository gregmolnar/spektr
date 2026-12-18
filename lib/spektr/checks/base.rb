module Spektr
  class Checks::Base
    attr_accessor :name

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
    def latest_assignment(read)
      offset = read.location.start_offset
      scope = @target.def_at(offset)
      @target.lvar_writes.select do |write|
        write.name == read.name && write.end_offset <= offset && @target.def_at(write.start_offset).equal?(scope)
      end.max_by(&:start_offset)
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

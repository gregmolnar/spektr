module Spektr
  # Decides whether an expression can carry a value loaded from the database:
  # records and relations of the app's models, their attributes and associations
  # (`@post.title`, `@posts.each { |post| post.body }`). Data flows the same way
  # as for user input.
  class ModelTaint < Taint
    RECORD_METHODS = (QUERY_METHODS + %i[new create create! build find_or_create_by find_or_initialize_by]).freeze

    private

    # `self` in an instance method of a model, or in a block in its class body
    # (callbacks such as `after_create { ... }` run on the record), is a record.
    def evaluate(node, target)
      return true if node.is_a?(Prism::SelfNode) && record_self?(node, target)

      super
    end

    def record_self?(node, target)
      return false unless @app.models.include?(target)

      offset = node.location.start_offset
      return false if target.namespace_at(offset).is_a?(Prism::SingletonClassNode)

      definition = target.def_at(offset)
      definition ? definition.receiver.nil? : target.blocks_at(offset).any?
    end

    def source_call?(node, _target)
      return false if safe_call?(node)

      receiver = node.receiver
      (receiver.is_a?(Prism::ConstantReadNode) || receiver.is_a?(Prism::ConstantPathNode)) &&
        RECORD_METHODS.include?(node.name) && model_constant?(receiver)
    end
  end
end

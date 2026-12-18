module Spektr
  # Decides whether an expression can carry a value loaded from the database:
  # records and relations of the app's models, their attributes and associations
  # (`@post.title`, `@posts.each { |post| post.body }`). Data flows the same way
  # as for user input.
  class ModelTaint < Taint
    RECORD_METHODS = (QUERY_METHODS + %i[new create create! build find_or_create_by find_or_initialize_by]).freeze

    private

    def source_call?(node, _target)
      return false if safe_call?(node)

      receiver = node.receiver
      (receiver.is_a?(Prism::ConstantReadNode) || receiver.is_a?(Prism::ConstantPathNode)) &&
        RECORD_METHODS.include?(node.name) && model_constant?(receiver)
    end
  end
end

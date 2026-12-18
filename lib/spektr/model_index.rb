module Spektr
  # Names that refer to records of the app's models: the models themselves
  # (`Post`, `@post`, `@posts`) and their associations and attachments
  # (`post.author`, `post.comments`, `post.cover_image`).
  class ModelIndex
    ASSOCIATIONS = %i[
      belongs_to has_one has_many has_and_belongs_to_many
      has_one_attached has_many_attached
    ].freeze

    def initialize(app)
      @app = app
    end

    # Whether a variable or method named name holds a record (or records).
    def record_name?(name)
      name = name.to_s.delete_prefix('@')
      model_names.include?(name) || association_names.include?(name)
    end

    # Whether a constant (`Post`, `Admin::Post`) names one of the app's models.
    def model_constant?(name)
      model_names.include?(underscore(name.to_s.split('::').last))
    end

    def model_names
      @model_names ||= @app.models.filter_map(&:definition_name).flat_map do |class_name|
        singular = underscore(class_name.split('::').last)
        [singular, pluralize(singular)]
      end.to_set
    end

    # Instance methods named name in the app's models, as [body, model] pairs:
    # `def name` and `define_method(:name) do ... end`.
    def method_definitions(name)
      @method_definitions ||= @app.models.flat_map do |model|
        defined = model.methods.reject(&:receiver).map { |definition| [definition.name, definition.body, model] }
        generated = model.calls.filter_map do |call|
          next unless call.name == :define_method && call.block.is_a?(Prism::BlockNode)

          method_name = call.arguments&.arguments&.first
          [method_name.unescaped.to_sym, call.block.body, model] if method_name.is_a?(Prism::SymbolNode)
        end
        defined + generated
      end.group_by(&:first)
      @method_definitions.fetch(name.to_sym, []).map { |_name, body, model| [body, model] }
    end

    def association_names
      @association_names ||= @app.models.flat_map do |model|
        model.calls.select { |call| call.receiver.nil? && ASSOCIATIONS.include?(call.name) }.filter_map do |call|
          argument = call.arguments&.arguments&.first
          argument.unescaped if argument.is_a?(Prism::SymbolNode)
        end
      end.to_set
    end

    private

    def underscore(name)
      name.gsub(/([A-Z\d]+)([A-Z][a-z])/, '\1_\2').gsub(/([a-z\d])([A-Z])/, '\1_\2').downcase
    end

    def pluralize(word)
      if word.end_with?('y') && !word.end_with?('ay', 'ey', 'oy', 'uy')
        "#{word.delete_suffix('y')}ies"
      elsif word.end_with?('s', 'x', 'z', 'ch', 'sh')
        "#{word}es"
      else
        "#{word}s"
      end
    end
  end
end

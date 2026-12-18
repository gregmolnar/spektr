module Spektr
  class Checks
    # User input choosing which class or method to use: params[:type].constantize
    # can instantiate any class, method(params[:name]) call any method.
    class UnsafeReflection < Base
      # The receiver names a constant.
      CONSTANTIZE = %i[constantize safe_constantize].freeze
      # The first argument names a constant.
      CONST_GET = %i[const_get qualified_const_get constantize safe_constantize].freeze
      # The first argument names a method.
      METHOD_LOOKUP = %i[method public_method instance_method public_instance_method].freeze

      def initialize(app, target)
        super
        @name = "Unsafe reflection"
        @type = "Remote Code Execution"
        @targets = ["Spektr::Targets::Base", "Spektr::Targets::Controller", "Spektr::Targets::Model", "Spektr::Targets::View"]
      end

      def run
        return unless super

        @target.calls.each do |call|
          if CONSTANTIZE.include?(call.name) && call.receiver && call.arguments.nil?
            report(call, call.receiver, "Unsafe reflection: user supplied value in #{call.name}")
          elsif CONST_GET.include?(call.name) && call.receiver && (name = call.arguments&.arguments&.first)
            # Object.const_get(params[:type]), ActiveSupport::Inflector.constantize(params[:type])
            report(call, name, "Unsafe reflection: user supplied value in #{call.name}")
          elsif METHOD_LOOKUP.include?(call.name) && (name = call.arguments&.arguments&.first)
            report(call, name, "Unsafe reflection: user supplied value in #{call.name}")
          elsif call.block.is_a?(Prism::BlockArgumentNode) && symbol_conversion?(call.block.expression)
            # items.map(&params[:method].to_sym)
            report(call, call.block.expression, "Unsafe reflection: user supplied method called through a block argument")
          end
        end
      end

      private

      def report(call, value, message)
        return if !user_input?(value) || allowlisted?(value, call)

        warn! @target, self, call.location, message, partial_name?(value) ? :medium : :high
      end

      def symbol_conversion?(node)
        node.is_a?(Prism::CallNode) && %i[to_sym to_proc intern].include?(node.name)
      end

      # "Reports::#{params[:type]}Report": only constants matching the
      # pattern can be reached.
      def partial_name?(node)
        node = resolve_value(node)
        node.is_a?(Prism::InterpolatedStringNode) && node.parts.any? { |part| part.is_a?(Prism::StringNode) && !part.unescaped.empty? }
      end
    end
  end
end

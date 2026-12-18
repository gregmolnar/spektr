module Spektr
  class Checks
    class Sqli < Base
      # Methods whose first argument is a SQL fragment.
      METHODS = %i[
        average count maximum minimum sum exists?
        find_by find_by! find_or_create_by find_or_create_by!
        find_or_initialize_by from group having joins lock
        where not select rewhere reselect update_all find_by_sql
        delete_by destroy_by
      ].freeze

      # Methods that also accept conditions as ["sql with ?", bind values].
      CONDITION_METHODS = %i[
        exists? find_by find_by! find_or_create_by find_or_create_by! find_or_initialize_by
        having where not rewhere update_all find_by_sql delete_by destroy_by
      ].freeze

      def initialize(app, target)
        super
        @name = "SQL Injection"
        @type = "SQL Injection"
        @targets = ["Spektr::Targets::Base", "Spektr::Targets::Controller", "Spektr::Targets::Model"]
      end

      def run
        return unless super

        METHODS.each do |method|
          @target.find_calls(method).each do |call|
            check_argument(call.arguments&.arguments&.first, method, call)
          end
        end
        @target.find_calls(:calculate).each do |call|
          check_argument(call.arguments&.arguments&.[](1), :calculate, call)
        end
      end

      private

      def check_argument(argument, method, call)
        return if argument.nil?
        return if safe_conditions?(resolve_value(argument), method)

        if user_input?(argument)
          warn! @target, self, call.location, "Possible SQL Injection at #{method}"
        end
      end

      # Conditions that Rails quotes or binds itself.
      def safe_conditions?(node, method)
        case node
        when Prism::HashNode, Prism::KeywordHashNode
          # values are bound, but keys are inserted as column names
          node.elements.none? do |element|
            element.is_a?(Prism::AssocNode) ? user_input?(element.key) : user_input?(element)
          end
        when Prism::ArrayNode
          # ["title = ?", params[:title]]: only the SQL fragment matters
          CONDITION_METHODS.include?(method) && !user_input?(node.elements.first)
        else
          # params.require(:post).permit(:title) is a hash
          params_state(node) == :permitted
        end
      end
    end
  end
end

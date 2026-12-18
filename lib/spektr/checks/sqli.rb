module Spektr
  class Checks
    class Sqli < Base
      # Methods whose first argument is a SQL fragment.
      METHODS = %i[
        average count maximum minimum sum exists?
        find_by find_by! find_or_create_by find_or_create_by!
        find_or_initialize_by from group having joins lock
        where not select rewhere reselect update_all find_by_sql count_by_sql
        delete_by destroy_by
      ].freeze

      # Methods that also accept conditions as ["sql with ?", bind values].
      CONDITION_METHODS = %i[
        exists? find_by find_by! find_or_create_by find_or_create_by! find_or_initialize_by
        having where not rewhere update_all find_by_sql count_by_sql delete_by destroy_by
        select_all select_one select_value select_values select_rows
      ].freeze

      # Methods whose arguments are columns or SQL fragments. Since Rails 6.0
      # they raise on anything but column names unless wrapped in Arel.sql.
      ORDER_METHODS = %i[order reorder pluck pick].freeze

      # Raw SQL methods of a database connection.
      CONNECTION_METHODS = %i[
        execute exec_query exec_insert exec_update exec_delete
        select_all select_one select_value select_values select_rows
        insert update delete exec async_exec exec_params
      ].freeze
      CONNECTIONS = %i[connection lease_connection raw_connection].freeze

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
        check_order_methods
        check_connection_methods
        @target.find_calls(:sql, :Arel).each do |call|
          check_argument(call.arguments&.arguments&.first, :"Arel.sql", call)
        end
      end

      private

      def check_order_methods
        confidence = order_confidence
        return unless confidence

        ORDER_METHODS.each do |method|
          @target.find_calls(method).each do |call|
            call.arguments&.arguments&.each do |argument|
              check_argument(argument, method, call, confidence)
            end
          end
        end
      end

      # nil when Rails rejects raw SQL in order and pluck (6.0+).
      def order_confidence
        version = @app.rails_version
        return :medium if version.nil?

        version < Gem::Version.new("6.0") ? :high : nil
      end

      def check_connection_methods
        CONNECTION_METHODS.each do |method|
          @target.find_calls(method).each do |call|
            next unless connection?(call.receiver)

            check_argument(call.arguments&.arguments&.first, method, call)
          end
        end
      end

      # ActiveRecord::Base.connection, Post.lease_connection, a variable holding
      # one, or the block parameter of with_connection.
      def connection?(node)
        case node
        when Prism::CallNode
          CONNECTIONS.include?(node.name)
        when Prism::LocalVariableReadNode
          value = resolve_value(node)
          if value.equal?(node)
            yielding_call(node, @target)&.name == :with_connection
          else
            connection?(value)
          end
        else
          false
        end
      end

      def check_argument(argument, method, call, confidence = :high)
        return if argument.nil?
        # reported as Arel.sql
        return if method != :"Arel.sql" && arel_sql?(argument)
        return if safe_conditions?(resolve_value(argument), method)

        if user_input?(argument)
          warn! @target, self, call.location, "Possible SQL Injection at #{method}", confidence
        end
      end

      def arel_sql?(node)
        node.is_a?(Prism::CallNode) && node.name == :sql && node.receiver.is_a?(Prism::ConstantReadNode) && node.receiver.name == :Arel
      end

      # Conditions that Rails quotes or binds itself.
      def safe_conditions?(node, method)
        case node
        when Prism::HashNode, Prism::KeywordHashNode
          # order(column => :asc) quotes the column; elsewhere values are bound,
          # but keys are inserted as column names
          ORDER_METHODS.include?(method) || node.elements.none? do |element|
            element.is_a?(Prism::AssocNode) ? user_input?(element.key) : user_input?(element)
          end
        when Prism::ArrayNode
          # ["title = ?", params[:title]]: only the SQL fragment matters
          CONDITION_METHODS.include?(method) && !user_input?(node.elements.first)
        when Prism::SymbolNode
          true
        else
          # params.require(:post).permit(:title) is a hash
          params_state(node) == :permitted
        end
      end
    end
  end
end

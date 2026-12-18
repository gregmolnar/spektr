module Spektr
  class Checks
    class LinkToHref < Base
      # Route helpers build the href themselves and escape any interpolated
      # values, so user input reaching one is not an XSS sink.
      ROUTE_HELPER = /_url$|_path$/

      # A literal start that fixes the scheme of the URL: user input after it
      # cannot turn the link into javascript: or data:.
      FIXED_SCHEME = %r{\A(?:/|\?|#|\./|\.\./|(?:https?|mailto|tel|sms|ftp):)}i

      def initialize(app, target)
        super
        @name = "XSS in href param of link_to"
        @type = "Cross-Site Scripting"
        @targets = ["Spektr::Targets::Base", "Spektr::Targets::Controller", "Spektr::Targets::View"]
      end

      def run
        return unless super

        @target.find_calls(:link_to).each do |call|
          next unless call.arguments

          # link_to(href) { body } or link_to(body, href)
          href = call.block ? call.arguments.arguments.first : call.arguments.arguments[1]
          next unless href

          ::Spektr.logger.debug "#{@target.path}  #{call.location.start_line} #{href.inspect}"
          next if safe_href?(href)

          if unsafe_href?(href, @app.taint)
            warn! @target, self, call.location, "Cross-Site Scripting: Unsafe user supplied value in link_to"
          elsif model_attribute_href?(href)
            # e.g. a website stored on a user's profile: javascript: URLs run
            # in the browser of whoever clicks the link
            warn! @target, self, call.location, "Cross-Site Scripting: Unsafe model attribute in link_to", :medium
          end
        end
      end

      private

      # An attribute of a record (`@user.website`), possibly through variables.
      # Bare variables and helper calls hold records here (mailer params,
      # partial locals), model methods returning fixed URLs are safe.
      def model_attribute_href?(node, target = @target, depth = 0)
        return false if depth > 4

        case node
        when Prism::InstanceVariableReadNode
          @app.taint.ivar_assignments(node, target).any? do |write, write_target|
            model_attribute_href?(write.value, write_target, depth + 1)
          end
        when Prism::LocalVariableReadNode
          write = latest_assignment(node, target)
          write ? model_attribute_href?(write.value, target, depth + 1) : false
        when Prism::IfNode
          [node.statements, node.subsequent&.statements].any? { |branch| model_attribute_href?(last_expression(branch), target, depth + 1) }
        when Prism::ParenthesesNode, Prism::StatementsNode
          model_attribute_href?(last_expression(node), target, depth + 1)
        when Prism::CallNode
          return false if node.receiver.nil? || bare_lookup?(node) || safe_href?(node, target) || safe_model_method?(node.name)

          @app.model_taint.tainted?(node, target)
        when Prism::InterpolatedStringNode
          !fixed_scheme?(node) && @app.model_taint.tainted?(node, target)
        else
          false
        end
      end

      # params[:report] in a mailer, local_assigns[:post]: records passed in
      def bare_lookup?(node)
        %i[[] fetch dig].include?(node.name) && node.receiver.is_a?(Prism::CallNode) &&
          node.receiver.receiver.nil? && node.receiver.arguments.nil?
      end

      # A method defined in the models that always returns a fixed URL, e.g.
      #   def stripe_dashboard_url = "https://dashboard.stripe.com/invoices/#{stripe_id}"
      # Methods it delegates to are checked the same way; a method already being
      # checked is assumed safe.
      def safe_model_method?(name, checking = [])
        return true if checking.include?(name)

        definitions = @app.model_index.method_definitions(name)
        definitions.any? && definitions.all? do |body, model|
          next false unless body

          returns = descendants(body, Prism::ReturnNode).map(&:arguments)
          [last_expression(body), *returns].all? { |value| fixed_url?(value, model, checking + [name]) }
        end
      end

      def fixed_url?(node, target, checking)
        case node
        when nil, Prism::NilNode, Prism::StringNode
          true
        when Prism::ArgumentsNode
          node.arguments.all? { |argument| fixed_url?(argument, target, checking) }
        when Prism::InterpolatedStringNode
          fixed_scheme?(node)
        when Prism::OrNode, Prism::AndNode
          fixed_url?(node.left, target, checking) && fixed_url?(node.right, target, checking)
        when Prism::IfNode, Prism::UnlessNode
          else_branch = node.is_a?(Prism::IfNode) ? node.subsequent : node.else_clause
          fixed_url?(last_expression(node.statements), target, checking) &&
            fixed_url?(last_expression(else_branch&.statements), target, checking)
        when Prism::ParenthesesNode, Prism::StatementsNode
          fixed_url?(last_expression(node), target, checking)
        when Prism::LocalVariableReadNode
          # url = "https://..."; url += "/#{id}": appending keeps the scheme
          write = full_assignment(node, target)
          write ? fixed_url?(write.value, target, checking) : false
        when Prism::CallNode
          if route_helper?(node) || fixed_scheme?(node)
            true
          elsif (node.arguments.nil? && @app.model_index.association_names.include?(node.name.to_s)) || record?(node, target)
            # check / raw_transaction.check / comments.first: a record links to its route
            true
          elsif node.name == :try && node.arguments&.arguments&.first.is_a?(Prism::SymbolNode)
            safe_model_method?(node.arguments.arguments.first.unescaped.to_sym, checking)
          elsif node.receiver || node.arguments.nil?
            # other.url, self.url or url: another model method
            safe_model_method?(node.name, checking)
          else
            false
          end
        else
          false
        end
      end

      # The latest `x = value` before a read of x, skipping `x += ...`.
      def full_assignment(read, target)
        offset = read.location.start_offset
        scope = target.def_at(offset)
        target.lvar_writes.select do |write|
          write.kill && write.name == read.name && write.end_offset <= offset && target.def_at(write.start_offset).equal?(scope)
        end.max_by(&:start_offset)
      end

      def descendants(node, type, found = [])
        node.compact_child_nodes.each do |child|
          next if child.is_a?(Prism::DefNode)

          found << child if child.is_a?(type)
          descendants(child, type, found)
        end
        found
      end

      # URLs generated for attachments: post.cover_image.url
      ATTACHMENT_URLS = %i[url service_url path].freeze

      def safe_href?(node, target = @target)
        route_helper?(node) || fixed_scheme?(node) || record?(node, target) || attachment_url?(node, target)
      end

      def attachment_url?(node, target = @target)
        node.is_a?(Prism::CallNode) && ATTACHMENT_URLS.include?(node.name) && record?(node.receiver, target)
      end

      # User input that is not a record. An instance variable is unsafe when one
      # of its assignments is, so records assigned elsewhere do not hide it and
      # unrelated assignments do not cause a warning.
      def unsafe_href?(node, taint, target = @target, depth = 0)
        return false unless taint.tainted?(node, target)
        return true unless node.is_a?(Prism::InstanceVariableReadNode) && depth < 4

        @app.taint.ivar_assignments(node, target).any? do |write, write_target|
          !safe_href?(write.value, write_target) && unsafe_href?(write.value, taint, write_target, depth + 1)
        end
      end

      # post_path(...), but not a variable named like one (@return_url)
      def route_helper?(node)
        node.is_a?(Prism::CallNode) && node.receiver.nil? && node.name.to_s.match?(ROUTE_HELPER)
      end

      # "/posts?q=#{params[:q]}" or "https://example.com/" + params[:path]
      def fixed_scheme?(node)
        case node
        when Prism::InterpolatedStringNode
          first = node.parts.first
          if first.is_a?(Prism::StringNode)
            first.unescaped.match?(FIXED_SCHEME)
          else
            # "#{post_url(post)}#comments": starts with a full route URL
            first.is_a?(Prism::EmbeddedStatementsNode) && (url = first.statements&.body&.last).is_a?(Prism::CallNode) &&
              url.receiver.nil? && url.name.end_with?('_url')
          end
        when Prism::CallNode
          node.name == :+ && (node.receiver.is_a?(Prism::StringNode) ? node.receiver.unescaped.match?(FIXED_SCHEME) : fixed_scheme?(node.receiver))
        else
          false
        end
      end
    end
  end
end

module Spektr
  class Checks
    # Open redirects: redirect_to with a user supplied URL sends users to any site.
    class Redirect < Base
      ROUTE_HELPER = /_(path|url)\z/

      # Route helper options that change the host of the URL.
      HOST_OPTIONS = %w[host domain subdomain protocol port].freeze

      # A literal start that fixes the host: "/path" (not "//host"), "?query",
      # "#fragment" or "https://example.com/".
      FIXED_HOST = %r{\A(?:/(?![/\\])|\?|#|[a-z][a-z0-9+.-]*://[^/?#]+[/?#])}i

      def initialize(app, target)
        super
        @name = "Open redirect"
        @type = "Redirect"
        @targets = ["Spektr::Targets::Controller"]
      end

      def run
        return unless super

        @target.find_calls(:redirect_to).each { |call| check_redirect(call, call.arguments&.arguments&.first) }
        @target.find_calls(:redirect_back_or_to).each { |call| check_redirect(call, call.arguments&.arguments&.first) }
        @target.find_calls(:redirect_back).each { |call| check_redirect(call, option(call, :fallback_location)) }
      end

      private

      def check_redirect(call, url)
        return if url.nil? || call.receiver
        # redirect_to notice: "..." has no URL
        return if url.is_a?(Prism::KeywordHashNode) && !url_options?(url)
        # Rails 7+ raises on redirects to other hosts unless allowed
        return if open_redirects_raise? && !allows_other_host?(call)
        return if safe_url?(url)
        # route helpers are not user input themselves, but their host can be
        return unless (url.is_a?(Prism::CallNode) && route_helper?(url)) ? host_options?(url) : user_input?(url)

        confidence = referer?(url) ? :medium : :high
        warn! @target, self, call.location, "Possible open redirect: user supplied value in #{call.name}", confidence
      end

      # redirect_to(controller: ..., action: ...) passes URL options, while
      # redirect_to(url, notice: ...) passes flash options after the URL.
      def url_options?(hash)
        hash.elements.any? do |element|
          element.is_a?(Prism::AssocSplatNode) ||
            (element.is_a?(Prism::AssocNode) && element.key.is_a?(Prism::SymbolNode) &&
              %w[controller action host only_path id].include?(element.key.unescaped))
        end
      end

      def safe_url?(node)
        case node
        when Prism::CallNode
          (route_helper?(node) && !host_options?(node)) || node.name == :url_from || record?(node) ||
            # params.permit(...).merge(only_path: true)
            (node.name == :merge && node.arguments&.arguments&.any? { |argument| hash?(argument) && only_path?(argument) })
        when Prism::InterpolatedStringNode
          node.parts.first.is_a?(Prism::StringNode) && node.parts.first.unescaped.match?(FIXED_HOST)
        when Prism::OrNode
          safe_url?(node.left) && safe_url?(node.right)
        when Prism::ParenthesesNode
          safe_url?(last_expression(node))
        when Prism::HashNode, Prism::KeywordHashNode
          # url_for options only leave the app when the host can be chosen
          only_path?(node) || !host_controlled?(node)
        else
          record?(node)
        end
      end

      def route_helper?(node)
        node.receiver.nil? && node.name.to_s.match?(ROUTE_HELPER)
      end

      # post_url(@post, host: params[:host])
      def host_options?(call)
        call.arguments&.arguments&.any? { |argument| hash?(argument) && host_controlled?(argument) }
      end

      def host_controlled?(hash)
        hash.elements.any? do |element|
          if element.is_a?(Prism::AssocSplatNode)
            user_input?(element)
          else
            element.key.is_a?(Prism::SymbolNode) && HOST_OPTIONS.include?(element.key.unescaped) && user_input?(element.value)
          end
        end
      end

      def hash?(node)
        node.is_a?(Prism::KeywordHashNode) || node.is_a?(Prism::HashNode)
      end

      def only_path?(hash)
        hash.elements.any? do |element|
          element.is_a?(Prism::AssocNode) && element.key.is_a?(Prism::SymbolNode) &&
            element.key.unescaped == "only_path" && element.value.is_a?(Prism::TrueNode)
        end
      end

      def referer?(node)
        node.is_a?(Prism::CallNode) && %i[referer referrer].include?(node.name)
      end

      def allows_other_host?(call)
        option(call, :allow_other_host).is_a?(Prism::TrueNode)
      end

      def option(call, name)
        hash = call.arguments&.arguments&.find { |argument| argument.is_a?(Prism::KeywordHashNode) }
        hash&.elements&.find do |element|
          element.is_a?(Prism::AssocNode) && element.key.is_a?(Prism::SymbolNode) && element.key.unescaped == name.to_s
        end&.value
      end

      # config.action_controller.raise_on_open_redirects, or load_defaults 7.0+
      def open_redirects_raise?
        return @app.open_redirects_raise unless @app.open_redirects_raise.nil?

        configs = [@app.production_config, *@app.config_files, *@app.initializers].compact
        setting = configs.flat_map { |config| config.find_calls(:raise_on_open_redirects=) }.last
        @app.open_redirects_raise =
          if setting
            setting.arguments&.arguments&.first.is_a?(Prism::TrueNode)
          else
            configs.flat_map { |config| config.find_calls(:load_defaults) }.any? do |call|
              version = call.arguments&.arguments&.first
              value = version.respond_to?(:unescaped) ? version.unescaped : version&.slice
              value.to_s.match?(/\A\d+(\.\d+)?\z/) && Gem::Version.new(value) >= Gem::Version.new("7.0")
            end
          end
      end
    end
  end
end

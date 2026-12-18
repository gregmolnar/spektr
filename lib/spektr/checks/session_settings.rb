module Spektr
  class Checks
    # Detects insecure session cookie settings: httponly: false, secure: false,
    # same_site: :none, or disabled cookies_same_site_protection.
    class SessionSettings < Base
      def initialize(app, target)
        super
        @name = "Session Setting"
        @type = "Session Setting"
        @targets = ["Spektr::Targets::Base", "Spektr::Targets::Config"]
      end

      def run
        return unless super

        check_session_store
        check_session_options_assignment
        check_session_options_index_assignment
        check_cookies_same_site_protection
      end

      private

      def check_session_store
        @target.find_calls(:session_store).each do |call|
          (call.arguments&.arguments || []).each do |arg|
            check_options_hash(arg) if arg.is_a?(Prism::HashNode) || arg.is_a?(Prism::KeywordHashNode)
          end
        end
      end

      def check_session_options_assignment
        @target.find_calls(:session_options=).each do |call|
          arg = call.arguments&.arguments&.first
          check_options_hash(arg) if arg.is_a?(Prism::HashNode) || arg.is_a?(Prism::KeywordHashNode)
        end
      end

      def check_session_options_index_assignment
        @target.find_calls(:[]=).each do |call|
          next unless call.receiver.is_a?(Prism::CallNode) && call.receiver.name == :session_options

          args = call.arguments&.arguments || []
          next unless args.size >= 2

          check_option(key_name(args[0]), args[1], call.location)
        end
      end

      def check_cookies_same_site_protection
        @target.find_calls(:cookies_same_site_protection=).each do |call|
          arg = call.arguments&.arguments&.first
          next unless arg

          if arg.is_a?(Prism::NilNode) || arg.is_a?(Prism::FalseNode) || none_value?(arg)
            warn! @target, self, call.location, "Cookie SameSite protection is disabled", :medium
          end
        end
      end

      def check_options_hash(hash_node)
        hash_node.elements.each do |element|
          next unless element.is_a?(Prism::AssocNode)

          check_option(key_name(element.key), element.value, element.location)
        end
      end

      def check_option(key, value, location)
        case key
        when "httponly", "http_only"
          if value.is_a?(Prism::FalseNode)
            warn! @target, self, location, "Session cookies should be set to HTTP only", :high
          end
        when "secure"
          if value.is_a?(Prism::FalseNode)
            warn! @target, self, location, "Session cookie should be set to secure only", :high
          end
        when "same_site"
          if none_value?(value) || value.is_a?(Prism::NilNode) || value.is_a?(Prism::FalseNode)
            warn! @target, self, location, "Session cookie SameSite attribute is set to None", :medium
          end
        end
      end

      def key_name(node)
        case node
        when Prism::SymbolNode, Prism::StringNode
          node.unescaped
        end
      end

      def none_value?(node)
        case node
        when Prism::SymbolNode, Prism::StringNode
          node.unescaped.downcase == "none"
        end
      end
    end
  end
end

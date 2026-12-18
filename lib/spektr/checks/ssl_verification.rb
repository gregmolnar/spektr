module Spektr
  class Checks
    # Detects disabled TLS/SSL certificate verification such as
    # OpenSSL::SSL::VERIFY_NONE, ssl_verify: false, verify_ssl: false,
    # openssl_verify_mode: 'none', or Faraday ssl: { verify: false }.
    class SslVerification < Base
      FALSE_OPTION_KEYS = %w[ssl_verify verify_ssl ssl_verify_peer verify_peer ssl_verify_host verify_host].freeze
      FALSE_SETTERS = %i[ssl_verify= verify_ssl= ssl_verify_peer= verify_peer= ssl_verify_host= verify_host=].freeze
      NONE_MODE_KEYS = %w[ssl_verify_mode openssl_verify_mode verify_mode].freeze

      def initialize(app, target)
        super
        @name = "SSL Verification Bypass"
        @type = "SSL Verification Bypass"
        @targets = [
          "Spektr::Targets::Base",
          "Spektr::Targets::Controller",
          "Spektr::Targets::Model",
          "Spektr::Targets::Config"
        ]
      end

      def run
        return unless super
        return unless @target.ast

        walk(@target.ast.value)
      end

      private

      def walk(node)
        return if node.nil?

        case node
        when Prism::ConstantPathNode
          if constant_full_name(node) == "OpenSSL::SSL::VERIFY_NONE"
            warn! @target, self, node.location, "SSL certificate verification is disabled (OpenSSL::SSL::VERIFY_NONE)"
            return
          end
        when Prism::CallNode
          check_call(node)
        when Prism::AssocNode
          check_assoc(node)
        end

        node.compact_child_nodes.each { |child| walk(child) }
      end

      def check_call(call)
        arg = call.arguments&.arguments&.first
        return unless arg

        if call.name == :verify_mode=
          if zero_integer?(arg) || none_value?(arg)
            warn! @target, self, call.location, "SSL certificate verification is disabled"
          end
        elsif FALSE_SETTERS.include?(call.name) && arg.is_a?(Prism::FalseNode)
          warn! @target, self, call.location, "SSL certificate verification is disabled (#{call.name.to_s.delete_suffix('=')} = false)"
        elsif call.name == :verify= && ssl_receiver?(call.receiver) && arg.is_a?(Prism::FalseNode)
          warn! @target, self, call.location, "SSL certificate verification is disabled (ssl.verify = false)"
        end
      end

      def check_assoc(assoc)
        key = key_name(assoc.key)
        return unless key

        value = assoc.value
        if FALSE_OPTION_KEYS.include?(key) && value.is_a?(Prism::FalseNode)
          warn! @target, self, assoc.location, "SSL certificate verification is disabled (#{key}: false)"
        elsif NONE_MODE_KEYS.include?(key) && (none_value?(value) || zero_integer?(value))
          warn! @target, self, assoc.location, "SSL certificate verification is disabled (#{key})"
        elsif %w[ssl tls ssl_options].include?(key) && value.is_a?(Prism::HashNode)
          check_ssl_hash(value)
        end
      end

      def check_ssl_hash(hash_node)
        hash_node.elements.each do |element|
          next unless element.is_a?(Prism::AssocNode)

          nested_key = key_name(element.key)
          if nested_key == "verify" && element.value.is_a?(Prism::FalseNode)
            warn! @target, self, element.location, "SSL certificate verification is disabled (verify: false)"
          end
        end
      end

      def ssl_receiver?(receiver)
        return false unless receiver.is_a?(Prism::CallNode)

        %i[ssl tls ssl_options].include?(receiver.name)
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

      def zero_integer?(node)
        node.is_a?(Prism::IntegerNode) && node.value == 0
      end

      def constant_full_name(node)
        node.full_name.delete_prefix("::")
      rescue Prism::ConstantPathNode::DynamicPartsInConstantPathError
        nil
      end
    end
  end
end
